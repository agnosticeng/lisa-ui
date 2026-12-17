import Foundation

/// Each source, through its official interface. A search answers with numbered links, and with enough text to pick one.
extension WebVisit {
    /// A wiki of the Wikimedia sites, in a language: the one asked for, or English when that wiki does not exist.
    mutating func wiki(_ site: String, _ name: String, _ query: String, _ language: String, _ web: Web, namespace: String = "0") async throws -> String {
        struct Answer: Decodable {
            struct Found: Decodable { let title: String, index: Int, fullurl: URL, extract: String? }
            struct Pages: Decodable { let pages: [Found] }
            let query: Pages?
        }
        let url = Self.service("https://\(language).\(site)/w/api.php", [
            "action": "query", "format": "json", "formatversion": "2", "generator": "search", "gsrsearch": query, "gsrlimit": "6", "gsrnamespace": namespace,
            "prop": "extracts|info", "inprop": "url", "exintro": "1", "explaintext": "1", "exsentences": "2", "exlimit": "6"])
        let data: Data
        do { data = try await web.fetch(url) } catch where language != "en" && !(error is CancellationError) {
            return try await wiki(site, name, query, "en", web, namespace: namespace)
        }
        let found = try JSONDecoder().decode(Answer.self, from: data).query?.pages.sorted { $0.index < $1.index } ?? []
        guard !found.isEmpty else { return "\(name) has nothing on this. Try other keywords, or another language." }
        // The results' extracts may answer without a page being opened: their text needs its credit too.
        used("\(name): \(query)", Self.service("https://\(language).\(site)/w/index.php", ["search": query]).absoluteString, note: " (CC BY-SA 4.0)")
        return "\(name):\n" + found.map { "[\(number(.init(title: $0.title, url: $0.fullurl)))] \($0.title)\n\($0.extract?.trimmed ?? "")".trimmed }.joined(separator: "\n")
    }

    /// The world events of the last days, as Wikipedia's editors list them, each with its sources.
    mutating func news(_ query: String, _ web: Web) async throws -> String {
        struct Answer: Decodable { struct Parse: Decodable { let text: String }; let parse: Parse }
        let url = Self.service("https://en.wikipedia.org/w/api.php", ["action": "parse", "page": "Portal:Current_events", "prop": "text", "format": "json", "formatversion": "2"])
        var html = try JSONDecoder().decode(Answer.self, from: await web.fetch(url)).parse.text
        // The days, between the portal's boxes and its calendar.
        if let days = html.range(of: #"<div class="current-events">"#) { html = String(html[days.lowerBound...]) }
        if let more = html.range(of: #"class="current-events-more"#) { html = String(html[..<more.lowerBound]) }
        html = html.replacing(#/(?s)<ul class="current-events-navbar.*?<\/ul>/#, with: "")
        // A source's link becomes a mark, numbered only if its line is kept.
        html = html.replacing(#/<a [^>]*class="external text"[^>]*href="([^"]+)"[^>]*>(.*?)<\/a>/#) { "⟦\($0.1)|\(Markup.text($0.2))⟧" }
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 }.map(String.init)
        var lines: [String] = [], day = "", topic = ""
        for line in Markup.text(html).split(separator: "\n").map({ String($0).trimmed }) where !line.isEmpty {
            if line.wholeMatch(of: #/\w+ \d{1,2}, \d{4}.*/#) != nil { (day, topic) = (line.replacing(#/ \(\d{4}-\d\d-\d\d\)/#, with: ""), ""); continue }
            guard line.hasPrefix("- ") else { topic = line; continue }
            let plain = line.replacing(#/⟦[^|]*\|/#, with: "").lowercased().folding(options: .diacriticInsensitive, locale: nil)
            guard words.isEmpty || words.contains(where: { plain.contains($0.folding(options: .diacriticInsensitive, locale: nil)) }) else { continue }
            if !day.isEmpty { lines.append("\n" + day); day = "" }
            if !topic.isEmpty { lines.append(topic + ":"); topic = "" }
            var item = line
            while let mark = item.firstMatch(of: #/⟦([^|⟧]*)\|([^⟧]*)⟧/#) {
                item.replaceSubrange(mark.range, with: "\(mark.2) \(number(String(mark.2), String(mark.1)))".trimmed)
            }
            lines.append(item)
        }
        used("Wikipedia: Current events", "https://en.wikipedia.org/wiki/Portal:Current_events", note: " (CC BY-SA 4.0)")
        guard !lines.isEmpty else { return "No event of the last 7 days mentions “\(query)”. Search with fewer words, with none for all the news, or search Wikipedia." }
        return "World events of the last 7 days (Wikipedia, Current events). The numbers open the news reports:\n" + String(lines.joined(separator: "\n").trimmed.prefix(15_000))
    }

    /// The health topics of MedlinePlus, from the US National Library of Medicine.
    mutating func health(_ query: String, _ language: String, _ web: Web) async throws -> String {
        let url = Self.service("https://wsearch.nlm.nih.gov/ws/query", ["db": language == "es" ? "healthTopicsSpanish" : "healthTopics", "term": query, "retmax": "4"])
        let found = try Markup.xml(await web.fetch(url)).all("document").prefix(4)
        guard !found.isEmpty else { return "MedlinePlus has no topic on this. Try other words, in English." }
        var lines: [String] = []
        for document in found {
            let fields = Dictionary(document.all("content").map { ($0.attributes["name"] ?? "", Markup.text($0.text)) }) { first, _ in first }
            let title = fields["title"] ?? "", address = document.attributes["url"] ?? ""
            if lines.isEmpty { used("\(title) — MedlinePlus", address, note: " (information from MedlinePlus.gov)") }
            lines.append("\(number(title, address))\(title) \(address)\n\(String((fields["FullSummary"] ?? fields["snippet"] ?? "").prefix(1500)))")
        }
        return "MedlinePlus health topics:\n" + lines.joined(separator: "\n\n")
    }

    /// The labels of medicines sold in the United States, as their makers filed them.
    mutating func medicines(_ query: String, _ web: Web) async throws -> String {
        struct Answer: Decodable {
            struct Label: Decodable {
                let set_id: String?, effective_time: String?, openfda: [String: [String]]?
                let fields: [String: [String]]
                struct Key: CodingKey { let stringValue: String; init(stringValue: String) { self.stringValue = stringValue }; var intValue: Int? { nil }; init?(intValue: Int) { nil } }
                init(from decoder: any Decoder) throws {
                    let all = try decoder.container(keyedBy: Key.self)
                    set_id = try? all.decode(String.self, forKey: Key(stringValue: "set_id"))
                    effective_time = try? all.decode(String.self, forKey: Key(stringValue: "effective_time"))
                    openfda = try? all.decode([String: [String]].self, forKey: Key(stringValue: "openfda"))
                    fields = Dictionary(uniqueKeysWithValues: all.allKeys.compactMap { key in (try? all.decode([String].self, forKey: key)).map { (key.stringValue, $0) } })
                }
            }
            let results: [Label]
        }
        let name = query.replacing(#/["\\]/#, with: " ").trimmed
        let search = ["brand_name", "generic_name", "substance_name"].map { "openfda.\($0):\"\(name)\"" }.joined(separator: " ")
        let labels: [Answer.Label]
        do { labels = try JSONDecoder().decode(Answer.self, from: await web.fetch(Self.service("https://api.fda.gov/drug/label.json", ["search": search, "limit": "3"]))).results }
        catch let error as WebError where error.errorDescription == "Not found." { return "No US drug label names “\(name)”. Give the active substance, in English, such as ibuprofen." }
        guard let first = labels.first else { return "No US drug label names “\(name)”." }
        func title(_ label: Answer.Label) -> String {
            let brand = label.openfda?["brand_name"]?.first ?? name, generic = label.openfda?["generic_name"]?.first
            return generic.map { "\(brand) (\($0.lowercased()))" } ?? brand
        }
        func page(_ label: Answer.Label) -> String { label.set_id.map { "https://dailymed.nlm.nih.gov/dailymed/lookup.cfm?setid=\($0)" } ?? "https://open.fda.gov/" }
        used("\(title(first)) — drug label", page(first), note: " (openFDA, public domain)")
        let parts = ["purpose", "active_ingredient", "indications_and_usage", "dosage_and_administration", "boxed_warning", "contraindications", "do_not_use",
                     "warnings", "ask_doctor", "stop_use", "drug_interactions", "adverse_reactions", "pregnancy_or_breast_feeding"]
        let body = parts.compactMap { part in first.fields[part].map { "\(part.replacing("_", with: " ")): \(String($0.joined(separator: " ").trimmed.prefix(900)))" } }
        let others = labels.dropFirst().map { "\(number(title($0), page($0)))\(title($0))" }
        let about = [first.openfda?["manufacturer_name"]?.first, first.effective_time.map { "label of \($0.prefix(4))-\($0.dropFirst(4).prefix(2))" }].compactMap { $0 }
        return """
        US drug label of \(number(title(first), page(first)))\(title(first))\(about.isEmpty ? "" : " (\(about.joined(separator: ", ")))"), \(page(first)). \
        Names and doses may differ outside the United States.
        \(body.joined(separator: "\n"))
        """ + (others.isEmpty ? "" : "\nOther labels:\n" + others.joined(separator: "\n"))
    }

    /// Papers of arXiv. It asks for one request every 3 seconds, which the services keep to.
    mutating func arxiv(_ query: String, _ web: Web) async throws -> String {
        // A title, or all the words that matter: arXiv's search drops words such as "is" or "all", and then finds nothing.
        let common: Set<String> = ["the", "and", "for", "you", "are", "all", "with", "from", "that", "this", "what", "how", "why", "can", "does", "into", "about"]
        let phrase = query.replacing(#/["\\]/#, with: " ").trimmed
        let words = phrase.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map { $0.lowercased() }.filter { $0.count > 2 && !common.contains($0) }.prefix(8)
        func find(_ search: String) async throws -> [Markup.Node] {
            try Markup.xml(await web.fetch(Self.service("https://export.arxiv.org/api/query", ["search_query": search, "max_results": "5", "sortBy": "relevance"]))).all("entry")
        }
        var entries = words.count > 1 ? try await find("ti:\"\(phrase)\"") : []
        if entries.isEmpty, !words.isEmpty { entries = try await find(words.map { "all:\($0)" }.joined(separator: " AND ")) }
        guard !entries.isEmpty else { return "arXiv has no paper on this. Try other keywords, in English." }
        used("arXiv: \(query)", Self.service("https://arxiv.org/search/", ["query": query, "searchtype": "all"]).absoluteString)
        return "arXiv papers:\n" + entries.map { entry in
            let authors = entry.all("author").map { $0.first("name")?.text.trimmed ?? "" }
            let address = (entry.first("id")?.text.trimmed ?? "").replacing("http://", with: "https://")
            let title = entry.first("title")?.text.replacing(#/\s+/#, with: " ").trimmed ?? ""
            return """
            \(number(title, address))\(title) \(address) — \(authors.prefix(4).joined(separator: ", "))\(authors.count > 4 ? " et al." : ""), \(entry.first("published")?.text.prefix(10) ?? "")
            \(String((entry.first("summary")?.text.replacing(#/\s+/#, with: " ").trimmed ?? "").prefix(700)))
            """
        }.joined(separator: "\n\n")
    }

    /// Studies in PubMed, with their abstracts.
    mutating func pubmed(_ query: String, _ web: Web) async throws -> String {
        struct Search: Decodable { struct Result: Decodable { let idlist: [String] }; let esearchresult: Result }
        let base = "https://eutils.ncbi.nlm.nih.gov/entrez/eutils/"
        let ids = try JSONDecoder().decode(Search.self, from: await web.fetch(Self.service(base + "esearch.fcgi", [
            "db": "pubmed", "term": query, "retmode": "json", "retmax": "4", "sort": "relevance", "tool": "lisa"]))).esearchresult.idlist
        guard !ids.isEmpty else { return "PubMed has no study on this. Try other keywords, in English." }
        let abstracts = String(decoding: try await web.fetch(Self.service(base + "efetch.fcgi", [
            "db": "pubmed", "id": ids.joined(separator: ","), "rettype": "abstract", "retmode": "text", "tool": "lisa"])), as: UTF8.self)
        used("PubMed: \(query)", Self.service("https://pubmed.ncbi.nlm.nih.gov/", ["term": query]).absoluteString,
             note: " (National Library of Medicine; see https://www.ncbi.nlm.nih.gov/home/about/policies/)")
        let pages = ids.map { "\(number("PubMed \($0)", "https://pubmed.ncbi.nlm.nih.gov/\($0)/"))PMID \($0) https://pubmed.ncbi.nlm.nih.gov/\($0)/" }
        return "PubMed studies, in this order:\n" + pages.joined(separator: "\n") + "\n\n" + String(abstracts.trimmed.prefix(10_000))
    }

    /// The books of Project Gutenberg: old enough to be free, and read in full online.
    mutating func books(_ query: String, _ web: Web) async throws -> String {
        struct Answer: Decodable {
            struct Person: Decodable { let name: String, birth_year: Int?, death_year: Int? }
            struct Book: Decodable { let id: Int, title: String, authors: [Person], subjects: [String], languages: [String], formats: [String: String] }
            let results: [Book]
        }
        let books = try JSONDecoder().decode(Answer.self, from: await web.fetch(Self.service("https://gutendex.com/books/", ["search": query]))).results.prefix(5)
        guard !books.isEmpty else { return "Project Gutenberg has no book on this. It holds old books, mostly in English: try the title or the author." }
        used("Project Gutenberg: \(query)", Self.service("https://www.gutenberg.org/ebooks/search/", ["query": query]).absoluteString)
        return "Project Gutenberg books:\n" + books.map { book in
            let authors = book.authors.map { "\($0.name)\($0.birth_year.map { " (\($0)–\(book.authors.first?.death_year.map(String.init) ?? ""))" } ?? "")" }
            let page = number(book.title, "https://www.gutenberg.org/ebooks/\(book.id)")
            let read = book.formats.first { $0.key.hasPrefix("text/html") }.map { "\(number("Read \(book.title)", $0.value))read online" } ?? ""
            return "\(page)\(book.title) — \(authors.joined(separator: ", ")); \(book.languages.joined(separator: ", ")); \(book.subjects.prefix(3).joined(separator: "; ")). \(read)"
        }.joined(separator: "\n")
    }

    /// Artists, albums and songs of MusicBrainz, which asks for one request a second.
    mutating func music(_ query: String, _ web: Web) async throws -> String {
        struct Credit: Decodable { let name: String }
        struct Artists: Decodable {
            struct Span: Decodable { let begin: String?, end: String? }
            struct Artist: Decodable { let id: String, name: String, type: String?, country: String?, disambiguation: String?, `life-span`: Span? }
            let artists: [Artist]
        }
        struct Songs: Decodable {
            struct Release: Decodable { let title: String }
            struct Song: Decodable { let id: String, title: String, `first-release-date`: String?, `artist-credit`: [Credit]?, releases: [Release]? }
            let recordings: [Song]
        }
        let base = "https://musicbrainz.org/ws/2/"
        func ask(_ kind: String, _ limit: Int) async throws -> Data { try await web.fetch(Self.service(base + kind, ["query": query, "limit": "\(limit)", "fmt": "json"])) }
        // Two requests, a second apart: MusicBrainz answers that it is busy when asked faster.
        let artists = try JSONDecoder().decode(Artists.self, from: await ask("artist", 3)).artists
        let songs = try JSONDecoder().decode(Songs.self, from: await ask("recording", 8)).recordings
        guard !(artists.isEmpty && songs.isEmpty) else { return "MusicBrainz has nothing on this." }
        used("MusicBrainz: \(query)", Self.service("https://musicbrainz.org/search", ["query": query, "type": "artist"]).absoluteString, note: " (MusicBrainz)")
        func by(_ credit: [Credit]?) -> String { credit?.map(\.name).joined(separator: ", ") ?? "" }
        let lines = ["Artists:"] + artists.map { a in
            let span = [a.`life-span`?.begin, a.`life-span`?.end].compactMap { $0 }.joined(separator: " to ")
            return "\(number(a.name, "https://musicbrainz.org/artist/\(a.id)"))\(a.name) — \([a.type, a.country, span, a.disambiguation].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))"
        } + ["Songs:"] + songs.map { s in
            "\(number(s.title, "https://musicbrainz.org/recording/\(s.id)"))\(s.title) — \(by(s.`artist-credit`)), \(s.`first-release-date` ?? "")\(s.releases?.first.map { ", on \($0.title)" } ?? "")"
        }
        return "MusicBrainz:\n" + lines.joined(separator: "\n")
    }

    /// GitHub repositories, and the PyPI and npm packages of that name.
    mutating func code(_ query: String, _ web: Web) async throws -> String {
        struct Repositories: Decodable {
            struct Repository: Decodable { let full_name: String, html_url: String, description: String?, stargazers_count: Int, language: String?, pushed_at: String? }
            let items: [Repository]
        }
        struct Python: Decodable { struct Info: Decodable { let name: String, version: String, summary: String?, requires_python: String? }; let info: Info }
        struct Node: Decodable { let name: String, version: String, description: String? }
        var lines: [String] = []
        if query.wholeMatch(of: #/[A-Za-z0-9@][\w.\-\/@]*/#) != nil {
            let name = query.lowercased()
            if let python = try? JSONDecoder().decode(Python.self, from: await web.fetch(URL(string: "https://pypi.org/pypi/\(name.replacing("/", with: ""))/json")!)).info {
                lines.append("\(number("PyPI \(python.name)", "https://pypi.org/project/\(python.name)/"))PyPI package \(python.name) \(python.version): \(python.summary ?? "")\(python.requires_python.map { " (Python \($0))" } ?? "")")
            }
            if let path = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               let node = try? JSONDecoder().decode(Node.self, from: await web.fetch(URL(string: "https://registry.npmjs.org/\(path)/latest")!)) {
                lines.append("\(number("npm \(node.name)", "https://www.npmjs.com/package/\(node.name)"))npm package \(node.name) \(node.version): \(node.description ?? "")")
            }
        }
        if let found = try? JSONDecoder().decode(Repositories.self, from: await web.fetch(Self.service("https://api.github.com/search/repositories", ["q": query, "per_page": "5"]))) {
            lines += found.items.map { "\(number($0.full_name, $0.html_url))\($0.full_name) — \($0.description ?? ""), \($0.language ?? ""), \($0.stargazers_count) stars, updated \($0.pushed_at?.prefix(10) ?? "")" }
        }
        guard !lines.isEmpty else { return "Nothing found on GitHub, PyPI or npm. GitHub allows 60 searches an hour: if this is a common name, try later." }
        used("GitHub: \(query)", Self.service("https://github.com/search", ["q": query, "type": "repositories"]).absoluteString)
        return "Code:\n" + lines.joined(separator: "\n")
    }

    mutating func weather(_ place: String, _ web: Web) async throws -> String {
        struct Places: Decodable { struct Place: Decodable { let name: String, country: String?, latitude, longitude: Double }; let results: [Place]? }
        let places = try JSONDecoder().decode(Places.self, from: await web.fetch(Self.service("https://geocoding-api.open-meteo.com/v1/search", ["name": place, "count": "1"])))
        guard let found = places.results?.first else { throw WebError("No place is named \(place). Give the city alone.") }
        let at = ["latitude": "\(found.latitude)", "longitude": "\(found.longitude)", "timezone": "auto"]
        let data = try await web.fetch(Self.service("https://api.open-meteo.com/v1/forecast", at.merging([
            "forecast_days": "7", "current": "temperature_2m,apparent_temperature,precipitation,weather_code,wind_speed_10m",
            "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,precipitation_probability_max,uv_index_max"]) { a, _ in a }))
        let air = try? await web.fetch(Self.service("https://air-quality-api.open-meteo.com/v1/air-quality", at.merging([
            "current": "european_aqi,pm2_5,pm10,ozone,nitrogen_dioxide"]) { a, _ in a }))
        used("Weather data by Open-Meteo.com", "https://open-meteo.com/", note: " (CC BY 4.0)")
        // The model reads the service's JSON well; it only lacks the meaning of the codes.
        return """
        Weather in \(found.name), \(found.country ?? ""), as JSON. weather_code: 0 clear, 1-3 partly cloudy to overcast, 45-48 fog, 51-57 drizzle, 61-67 rain, \
        71-77 snow, 80-82 showers, 85-86 snow showers, 95-99 thunderstorm.
        \(String(decoding: data, as: UTF8.self))
        """ + (air.map { "\nAir quality (european_aqi: 0-20 good, 20-40 fair, 40-60 moderate, 60-80 poor, 80-100 very poor, over 100 extremely poor):\n" + String(decoding: $0, as: UTF8.self) } ?? "")
    }

    mutating func currency(_ from: String, _ to: String, _ amount: Double?, _ web: Web) async throws -> String {
        let code = #/[A-Za-z]{3}/#
        guard from.wholeMatch(of: code) != nil, to.isEmpty || to.wholeMatch(of: code) != nil else { throw WebError("Give currencies as three-letter codes, such as EUR or USD.") }
        var query = ["base": from.uppercased()]
        if !to.isEmpty { query["symbols"] = to.uppercased() }
        if let amount, amount > 0 { query["amount"] = "\(amount)" }
        let data: Data
        do { data = try await web.fetch(Self.service("https://api.frankfurter.dev/v1/latest", query)) }
        catch let error as WebError where error.errorDescription == "Not found." { throw WebError("The European Central Bank has no rate for \(from)\(to.isEmpty ? "" : " or \(to)").") }
        used("Exchange rates by Frankfurter, from the European Central Bank", "https://frankfurter.dev/")
        // Written out: a small model takes {"amount": 100, "rates": {"EUR": 93.42}} for 93.42 euros a dollar.
        struct Answer: Decodable { let amount: Double, base, date: String, rates: [String: Double] }
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...4)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))
        return "Reference rates of the European Central Bank of \(answer.date), published each working day around 16:00 CET:\n"
            + answer.rates.sorted { $0.key < $1.key }.map { "\(answer.amount.formatted(number)) \(answer.base) = \($0.value.formatted(number)) \($0.key)" }.joined(separator: "\n")
    }

    mutating func holidays(_ country: String, _ year: Int?, _ web: Web) async throws -> String {
        struct Holiday: Decodable { let date: String, localName: String, name: String, global: Bool?, counties: [String]? }
        guard country.wholeMatch(of: #/[A-Za-z]{2}/#) != nil else { throw WebError("Give the country as a two-letter code, such as FR.") }
        let year = year ?? Calendar.current.component(.year, from: .now), code = country.uppercased()
        let days: [Holiday]
        do { days = try JSONDecoder().decode([Holiday].self, from: await web.fetch(URL(string: "https://date.nager.at/api/v3/PublicHolidays/\(year)/\(code)")!)) }
        catch let error as WebError where error.errorDescription == "Not found." { throw WebError("There is no list of public holidays for \(code).") }
        catch is DecodingError { throw WebError("There is no list of public holidays for \(code) in \(year).") }
        used("Public holidays by Nager.Date", "https://date.nager.at/")
        return "Public holidays in \(code), \(year):\n" + days.map { day in
            "\(day.date) \(day.localName)\(day.localName == day.name ? "" : " (\(day.name))")\(day.global == false ? ", only in \(day.counties?.joined(separator: ", ") ?? "some regions")" : "")"
        }.joined(separator: "\n")
    }
}

/// Text out of HTML and XML.
enum Markup {
    /// The text of HTML: list items on their own lines, after "- ".
    static func text<S: StringProtocol>(_ html: S) -> String {
        var text = String(html).replacing(#/(?is)<(style|script)\b.*?<\/\1>/#, with: "")
        text = text.replacing(#/(?i)<li\b[^>]*>/#, with: "\n- ").replacing(#/(?i)<(br|p|div|h\d|tr|ul|ol|dd|dt)\b[^>]*>|<\/(p|div|h\d|li|tr)>/#, with: "\n")
        text = text.replacing(#/<[^>]*>/#, with: "")
        text = text.replacing(#/&(#\d+|#x[0-9a-fA-F]+|[a-zA-Z]+);/#) { match in
            let name = String(match.1)
            if name.hasPrefix("#x") { return Int(name.dropFirst(2), radix: 16).flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? "" }
            if name.hasPrefix("#") { return Int(name.dropFirst()).flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? "" }
            return ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—"][name] ?? "&\(name);"
        }
        return text.replacing("\u{a0}", with: " ").replacing(#/[ \t]+/#, with: " ").replacing(#/ *\n[\n ]*/#, with: "\n").trimmed
    }

    final class Node {
        let name: String, attributes: [String: String]
        var children: [Node] = [], text = ""
        init(_ name: String, _ attributes: [String: String]) { (self.name, self.attributes) = (name, attributes) }
        /// The elements of this name, however deep.
        func all(_ name: String) -> [Node] { children.flatMap { $0.name == name ? [$0] : $0.all(name) } }
        func first(_ name: String) -> Node? { children.first { $0.name == name } }
    }
    static func xml(_ data: Data) throws -> Node {
        final class Builder: NSObject, XMLParserDelegate {
            var stack = [Node("", [:])]
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
                let node = Node(name, attributes)
                stack.last!.children.append(node)
                stack.append(node)
            }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { if stack.count > 1 { stack.removeLast() } }
            func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last!.text += string }
            func parser(_ parser: XMLParser, foundCDATA block: Data) { stack.last!.text += String(decoding: block, as: UTF8.self) }
        }
        let parser = XMLParser(data: data), builder = Builder()
        parser.delegate = builder
        guard parser.parse() else { throw WebError("The service answered with something that is not XML.") }
        return builder.stack[0]
    }
}
