import Foundation

/// Wikidata's statements, written out for the model: "director: Christopher Nolan".
extension WebVisit {
    mutating func facts(_ query: String, _ language: String, _ web: Web) async throws -> String {
        struct Search: Decodable { struct Item: Decodable { let id: String, label: String?, description: String? }; let search: [Item] }
        func find(_ language: String) async throws -> [Search.Item] {
            try JSONDecoder().decode(Search.self, from: await web.fetch(Self.service("https://www.wikidata.org/w/api.php", [
                "action": "wbsearchentities", "search": query, "language": language, "uselang": language, "type": "item", "limit": "5", "format": "json"]))).search
        }
        var found = try await find(language)
        if found.isEmpty, language != "en" { found = try await find("en") }
        // The names alone failed: a search of all the words, such as "Oppenheimer 2023 film", finds the items whose descriptions hold them.
        if found.isEmpty {
            struct Text: Decodable { struct Query: Decodable { struct Hit: Decodable { let title: String }; let search: [Hit] }; let query: Query }
            let ids = try JSONDecoder().decode(Text.self, from: await web.fetch(Self.service("https://www.wikidata.org/w/api.php", [
                "action": "query", "list": "search", "srsearch": query, "srlimit": "5", "format": "json"]))).query.search.map(\.title).filter { $0.hasPrefix("Q") }
            if !ids.isEmpty {
                let data = try await web.fetch(Self.service("https://www.wikidata.org/w/api.php", [
                    "action": "wbgetentities", "ids": ids.joined(separator: "|"), "props": "labels|descriptions", "languages": language, "languagefallback": "1", "format": "json"]))
                let entities = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["entities"] as? [String: [String: Any]] ?? [:]
                found = ids.map { .init(id: $0, label: Self.label(entities[$0]?["labels"]), description: Self.label(entities[$0]?["descriptions"])) }
            }
        }
        guard let first = found.first else { return "Wikidata has nothing named “\(query)”. Give the name alone, as Wikipedia writes it." }
        let text = try await entity(first.id, language, web)
        let others = found.dropFirst().map { "\(number($0.label ?? $0.id, "https://www.wikidata.org/wiki/\($0.id)"))\($0.label ?? $0.id) — \($0.description ?? "")" }
        return text + (others.isEmpty ? "" : "\n\nOther matches, to open if this is not the one:\n" + others.joined(separator: "\n"))
    }

    mutating func entity(_ id: String, _ language: String, _ web: Web) async throws -> String {
        let api = "https://www.wikidata.org/w/api.php"
        let data = try await web.fetch(Self.service(api, ["action": "wbgetentities", "ids": id, "props": "labels|descriptions|claims|sitelinks/urls",
                                                          "languages": language, "languagefallback": "1", "sitefilter": "\(language)wiki|enwiki", "format": "json"]))
        guard let entity = ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["entities"] as? [String: Any])?[id] as? [String: Any] else {
            throw WebError("Wikidata has no item \(id).")
        }
        // The best statements of each property, the way Wikidata ranks them, then the labels of all they name.
        let claims = (entity["claims"] as? [String: [[String: Any]]] ?? [:]).sorted { Int($0.key.dropFirst()) ?? 0 < Int($1.key.dropFirst()) ?? 0 }
        var kept: [(property: String, statements: [[String: Any]])] = []
        for (property, statements) in claims where kept.count < 60 {
            let ranked = statements.filter { $0["rank"] as? String != "deprecated" && Self.shown(($0["mainsnak"] as? [String: Any]) ?? [:]) }
            let preferred = ranked.filter { $0["rank"] as? String == "preferred" }
            if !ranked.isEmpty { kept.append((property, Array((preferred.isEmpty ? ranked : preferred).prefix(20)))) }
        }
        var ids: [String] = []
        for (property, statements) in kept {
            ids.append(property)
            for statement in statements {
                ids += Self.names(statement["mainsnak"])
                ids += ((statement["qualifiers"] as? [String: [Any]])?["P453"] ?? []).flatMap(Self.names)
            }
        }
        var labels: [String: String] = [:]
        let wanted = Array(Set(ids).sorted().prefix(200))
        for start in stride(from: 0, to: wanted.count, by: 50) {
            let batch = wanted[start..<min(start + 50, wanted.count)]
            let data = try await web.fetch(Self.service(api, ["action": "wbgetentities", "ids": batch.joined(separator: "|"), "props": "labels",
                                                              "languages": language, "languagefallback": "1", "format": "json"]))
            for (key, value) in (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["entities"] as? [String: Any] ?? [:] {
                if let label = Self.label((value as? [String: Any])?["labels"]) { labels[key] = label }
            }
        }
        let lines = kept.compactMap { property, statements -> String? in
            let values = statements.compactMap { statement -> String? in
                guard let value = Self.value(statement["mainsnak"], labels) else { return nil }
                let qualifiers = statement["qualifiers"] as? [String: [Any]] ?? [:]
                let role = (qualifiers["P453"] ?? []).compactMap { Self.value($0, labels) }.first.map { " as \($0)" } ?? ""
                func first(_ property: String) -> String? { (qualifiers[property] ?? []).compactMap { Self.value($0, labels) }.first }
                let when: String? = switch (first("P585"), first("P580"), first("P582")) {
                case (let point?, _, _): point
                case (nil, let start?, let end?): "\(start) to \(end)"
                case (nil, let start?, nil): "from \(start)"
                case (nil, nil, let end?): "until \(end)"
                default: nil
                }
                return value + role + (when.map { " (\($0))" } ?? "")
            }
            return values.isEmpty ? nil : "\(labels[property] ?? property): \(values.joined(separator: "; "))"
        }
        let label = Self.label(entity["labels"]) ?? id, about = Self.label(entity["descriptions"]) ?? ""
        let page = "https://www.wikidata.org/wiki/\(id)"
        used("\(label) — Wikidata", page, note: " (Wikidata, CC0)")
        let header = "Wikidata \(number(label, page))\(label) — \(about)\n\(page)"
        let links = entity["sitelinks"] as? [String: [String: Any]] ?? [:]
        let article = (links["\(language)wiki"] ?? links["enwiki"]).flatMap { link in
            (link["url"] as? String).map { "\nWikipedia article: \(number(link["title"] as? String ?? label, $0))\($0)" }
        } ?? ""
        return header + article + "\n" + lines.joined(separator: "\n")
    }

    /// The values a reader can use: not the identifiers of other databases, nor files.
    private static func shown(_ snak: [String: Any]) -> Bool {
        snak["snaktype"] as? String == "value"
            && !["external-id", "commonsMedia", "geo-shape", "tabular-data", "math", "musical-notation", "wikibase-lexeme", "wikibase-form", "wikibase-sense",
                 "entity-schema"].contains(snak["datatype"] as? String ?? "")
    }
    private static func label(_ texts: Any?) -> String? {
        ((texts as? [String: Any])?.values.first as? [String: Any])?["value"] as? String
    }
    /// The items and units a statement names, whose labels it needs.
    private static func names(_ snak: Any?) -> [String] {
        guard let value = ((snak as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any] else { return [] }
        if let id = value["id"] as? String { return [id] }
        if let unit = value["unit"] as? String, unit != "1" { return [String(unit.split(separator: "/").last ?? "")] }
        return []
    }
    private static func value(_ snak: Any?, _ labels: [String: String]) -> String? {
        guard let snak = snak as? [String: Any], snak["snaktype"] as? String == "value", let data = snak["datavalue"] as? [String: Any] else { return nil }
        switch data["value"] {
        case let text as String: return text
        case let value as [String: Any]:
            if let id = value["id"] as? String { return labels[id] ?? id }
            if let text = value["text"] as? String { return text }
            if let amount = value["amount"] as? String {
                let unit = (value["unit"] as? String).flatMap { $0 == "1" ? nil : labels[String($0.split(separator: "/").last ?? "")] }
                return (amount.hasPrefix("+") ? String(amount.dropFirst()) : amount) + (unit.map { " \($0)" } ?? "")
            }
            if let time = value["time"] as? String, let precision = value["precision"] as? Int { return date(time, precision) }
            if let latitude = value["latitude"] as? Double, let longitude = value["longitude"] as? Double { return "\(latitude), \(longitude)" }
            return nil
        default: return nil
        }
    }
    /// "+1931-05-00T00:00:00Z" at month precision is "1931-05".
    private static func date(_ time: String, _ precision: Int) -> String? {
        let before = time.hasPrefix("-"), parts = time.dropFirst().prefix { $0 != "T" }.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = Int(parts[0]) else { return nil }
        let text = switch precision {
        case 11...: "\(year)-\(parts[1])-\(parts[2])"
        case 10: "\(year)-\(parts[1])"
        case 9: "\(year)"
        case 8: "\(year / 10 * 10)s"
        case 7: "century \((year - 1) / 100 + 1)"
        default: "about \(year)"
        }
        return before ? text + " BC" : text
    }
}
