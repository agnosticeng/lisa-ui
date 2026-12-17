import Foundation
import Testing
@testable import LisaWeb

@Test func webAddressesArePublicPagesOnly() {
    for good in ["https://en.wikipedia.org/wiki/Swift", "http://example.com/a?b=1"] { #expect(Web.address(URL(string: good)!)?.scheme == "https") }
    for bad in ["file:///etc/hosts", "https://localhost/", "http://127.0.0.1/", "https://192.168.1.1/admin", "https://[::1]/", "https://printer.local/",
                "https://user:pass@example.com/", "https://example.com:8443/", "javascript:alert(1)", "https://0x7f000001/", "https://intranet/"] {
        #expect(Web.address(URL(string: bad)!) == nil, "\(bad)")
    }
}

@Test func robotsRulesForLisa() {
    let robots = Robots("""
    User-agent: *
    Disallow: /private/
    Allow: /private/open$
    Disallow: /*.pdf$

    User-agent: GPTBot
    Disallow: /
    """)
    #expect(robots.allows(URL(string: "https://a.org/news/1")!))
    #expect(!robots.allows(URL(string: "https://a.org/private/x")!))
    #expect(robots.allows(URL(string: "https://a.org/private/open")!))
    #expect(!robots.allows(URL(string: "https://a.org/files/report.pdf")!) && robots.allows(URL(string: "https://a.org/files/report.pdf?x")!))
    // A group naming Lisa replaces the one for everyone.
    let named = Robots("User-agent: *\nDisallow: /\n\nUser-agent: Lisa\nDisallow: /admin")
    #expect(named.allows(URL(string: "https://a.org/page")!) && !named.allows(URL(string: "https://a.org/admin/x")!))
    #expect(!Robots("User-agent: *\nDisallow: /").allows(URL(string: "https://a.org/")!))
    #expect(!Robots("User-agent: *\nContent-Signal: search=yes, ai-input=no\nAllow: /").allows(URL(string: "https://a.org/x")!))
    #expect(Robots("").allows(URL(string: "https://a.org/x")!))
}

/// A web that answers from fixtures, by the longest start of the address, and remembers what it was asked.
final class FakeWeb: @unchecked Sendable {
    var asked: [String] = []
    var answers: [String: String] = [:]
    var pages: [String: WebPage] = [:]
    var web: Web {
        Web { url in
            self.asked.append(url.absoluteString)
            guard let answer = self.answers.filter({ url.absoluteString.hasPrefix($0.key) }).max(by: { $0.key.count < $1.key.count })?.value
            else { throw WebError("offline") }
            return Data(answer.utf8)
        } read: { url, given in
            self.asked.append("read \(url.absoluteString) \(given)")
            guard let page = self.pages[url.absoluteString] else { throw WebError("not found") }
            return page
        }
    }
}

extension WebVisit {
    mutating func run(_ tool: String, _ arguments: [String: String], on web: Web) async throws -> String {
        try await run(tool, { arguments[$0] }, on: web) { _ in }
    }
}

@Test func webVisitOpensOnlyNumberedLinks() async throws {
    let fake = FakeWeb()
    fake.answers["https://en.wikipedia.org/w/api.php"] = #"{"query":{"pages":[{"title":"Zorblax","index":1,"fullurl":"https://en.wikipedia.org/wiki/Zorblax","extract":"Zorblax is a fictional mineral."},{"title":"Other","index":2,"fullurl":"https://en.wikipedia.org/wiki/Other","extract":"Something else."}]}}"#
    // A Wikimedia article comes from the site's interface, as plain text; other pages from WebKit, with their links.
    fake.answers["https://en.wikipedia.org/w/api.php?action=query&explaintext=1"] = #"{"query":{"pages":[{"title":"Zorblax","fullurl":"https://en.wikipedia.org/wiki/Zorblax","extract":"Zorblax was first described in 1931 by Ada Quill."}]}}"#
    fake.pages["https://given.example.com/doc"] = WebPage(title: "Given", url: URL(string: "https://given.example.com/doc")!, text: "Given text.",
        links: [.init(title: "Ada Quill", url: URL(string: "https://quill.example.org/ada")!), .init(title: "Router", url: URL(string: "http://192.168.0.1/")!)])
    var visit = WebVisit()
    let intro = visit.start("Summarize https://given.example.com/doc please")
    #expect(intro.contains("[1] https://given.example.com/doc"))
    let found = try await visit.run("web_search", ["source": "wikipedia", "query": "zorblax"], on: fake.web)
    #expect(found.contains("[2] Zorblax") && found.contains("[3] Other") && !found.contains("https://"))
    let article = try await visit.run("web_open", ["number": "2"], on: fake.web)
    #expect(article.hasPrefix("Zorblax - Wikipedia\nhttps://en.wikipedia.org/wiki/Zorblax") && article.contains("1931"))
    #expect(!fake.asked.contains { $0.hasPrefix("read https://en.wikipedia.org") })
    #expect(try await visit.run("web_open", ["number": "9"], on: fake.web).hasPrefix("Error:"))
    let page = try await visit.run("web_open", ["number": "1"], on: fake.web)
    #expect(page.contains("Given text.") && page.contains("[4] Ada Quill") && !page.contains("192.168"))
    #expect(fake.asked.contains("read https://given.example.com/doc true"))
    #expect(try await visit.run("web_search", ["query": " "], on: fake.web).hasPrefix("Error:"))
    #expect(try await visit.run("web_search", ["source": "horoscope", "query": "leo"], on: fake.web).contains("Use one of: wikipedia, facts"))
    // Six actions, then the model must answer.
    #expect(visit.spent)
    #expect(try await visit.run("web_open", ["number": "2"], on: fake.web).hasPrefix("No more web actions"))
    let signed = visit.signed("Zorblax dates from 1931 ([Wikipedia](https://en.wikipedia.org/wiki/Zorblax)).")
    #expect(signed.contains("Sources:") && signed.contains("CC BY-SA") && signed.contains("given.example.com"))
}

/// Every tool the model is offered is one the visit runs, and every source of web_search is one it searches.
@Test func schemasMatchTheTools() async throws {
    let fake = FakeWeb()
    for schema in WebVisit.schemas {
        let tool = try #require(try JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
        var visit = WebVisit()
        #expect(!(try await visit.run(tool["name"] as! String, [:], on: fake.web)).contains("no tool named"))
    }
    for (source, _) in WebVisit.sources {
        var visit = WebVisit()
        #expect(!(try await visit.run("web_search", ["source": source, "query": "x"], on: fake.web)).contains("no source named"), "\(source)")
    }
}

@Test func wikidataStatementsReadAsText() async throws {
    let fake = FakeWeb()
    fake.answers["https://www.wikidata.org/w/api.php?action=wbsearchentities"] = #"{"search":[{"id":"Q1","label":"Zorblax","description":"fictional mineral"},{"id":"Q9","label":"Zorblax (band)","description":"band"}]}"#
    fake.answers["https://www.wikidata.org/w/api.php?action=wbgetentities&format=json&ids=Q1&"] = #"""
    {"entities":{"Q1":{"labels":{"en":{"language":"en","value":"Zorblax"}},"descriptions":{"en":{"language":"en","value":"fictional mineral"}},
     "sitelinks":{"enwiki":{"site":"enwiki","title":"Zorblax","url":"https://en.wikipedia.org/wiki/Zorblax"}},
     "claims":{
      "P61":[{"rank":"normal","mainsnak":{"snaktype":"value","datatype":"wikibase-item","datavalue":{"type":"wikibase-entityid","value":{"id":"Q2"}}}}],
      "P575":[{"rank":"normal","mainsnak":{"snaktype":"value","datatype":"time","datavalue":{"type":"time","value":{"time":"+1931-05-00T00:00:00Z","precision":10}}}}],
      "P2067":[{"rank":"normal","mainsnak":{"snaktype":"value","datatype":"quantity","datavalue":{"type":"quantity","value":{"amount":"+3.5","unit":"http://www.wikidata.org/entity/Q11570"}}}}],
      "P1082":[{"rank":"normal","mainsnak":{"snaktype":"value","datatype":"quantity","datavalue":{"type":"quantity","value":{"amount":"+10","unit":"1"}}},"qualifiers":{"P585":[{"snaktype":"value","datavalue":{"type":"time","value":{"time":"+2000-00-00T00:00:00Z","precision":9}}}]}},
               {"rank":"preferred","mainsnak":{"snaktype":"value","datatype":"quantity","datavalue":{"type":"quantity","value":{"amount":"+12","unit":"1"}}},"qualifiers":{"P585":[{"snaktype":"value","datavalue":{"type":"time","value":{"time":"+2020-00-00T00:00:00Z","precision":9}}}]}}],
      "P214":[{"rank":"normal","mainsnak":{"snaktype":"value","datatype":"external-id","datavalue":{"type":"string","value":"123456"}}}],
      "P161":[{"rank":"deprecated","mainsnak":{"snaktype":"value","datatype":"wikibase-item","datavalue":{"type":"wikibase-entityid","value":{"id":"Q3"}}}}]
     }}}}
    """#
    fake.answers["https://www.wikidata.org/w/api.php?action=wbgetentities&format=json&ids=P1082"] = #"""
    {"entities":{"Q2":{"labels":{"en":{"value":"Ada Quill"}}},"Q11570":{"labels":{"en":{"value":"kilogram"}}},"P61":{"labels":{"en":{"value":"discoverer or inventor"}}},
     "P575":{"labels":{"en":{"value":"time of discovery or invention"}}},"P2067":{"labels":{"en":{"value":"mass"}}},"P1082":{"labels":{"en":{"value":"population"}}}}}
    """#
    var visit = WebVisit()
    let text = try await visit.run("web_search", ["source": "facts", "query": "Zorblax"], on: fake.web)
    #expect(text.contains("Wikidata [1] Zorblax — fictional mineral\nhttps://www.wikidata.org/wiki/Q1"))
    #expect(text.contains("Wikipedia article: [2] https://en.wikipedia.org/wiki/Zorblax"))
    #expect(text.contains("discoverer or inventor: Ada Quill"))
    #expect(text.contains("time of discovery or invention: 1931-05"))
    #expect(text.contains("mass: 3.5 kilogram"))
    // The preferred value only, with its date; nothing deprecated, and no other database's identifiers.
    #expect(text.contains("population: 12 (2020)") && !text.contains("10 (2000)"))
    #expect(!text.contains("123456") && !text.contains("Q3"))
    #expect(text.contains("[3] Zorblax (band) — band"))
    #expect(visit.signed("").contains("(Wikidata, CC0)"))
}

@Test func newsKeepsTheMatchingEvents() async throws {
    let html = #"""
    <div>In the news: ignored</div><style>.current-events-more{}</style><div class="current-events">
    <div class="current-events-heading"><span class="summary">December&#160;17,&#160;2026<span style="display: none;">&#160;(<span>2026-12-17</span>)</span> (Thursday)</span>
    <ul class="current-events-navbar"><li><a href="x">edit</a></li></ul></div>
    <p><b>Business and economy</b></p>
    <ul><li><a href="/wiki/Asiana_Airlines">Asiana Airlines</a> merges with Korean Air. <a rel="nofollow" class="external text" href="https://news.example.com/asiana">(Yonhap)</a></li></ul>
    <p><b>Sports</b></p>
    <ul><li>The Zorblax Cup ends in a draw. <a class="external text" href="https://sport.example.com/cup">(AP)</a></li></ul>
    </div><div class="current-events-more"><a href="/wiki/x">More December 2026 events...</a></div><div>Calendar: ignored</div>
    """#
    let fake = FakeWeb()
    fake.answers["https://en.wikipedia.org/w/api.php?action=parse"] = String(data: try JSONSerialization.data(withJSONObject: ["parse": ["text": html]]), encoding: .utf8)!
    var visit = WebVisit()
    let none = try await visit.run("web_search", ["source": "news", "query": "volcano"], on: fake.web)
    #expect(none.contains("No event"))
    let all = try await visit.run("web_search", ["source": "news"], on: fake.web)
    #expect(all.contains("Asiana") && all.contains("Zorblax Cup"))
    let asiana = try await visit.run("web_search", ["source": "news", "query": "asiana merger"], on: fake.web)
    #expect(asiana.contains("December 17, 2026 (Thursday)") && asiana.contains("Business and economy:"))
    #expect(asiana.contains("- Asiana Airlines merges with Korean Air. (Yonhap) [1]"))
    #expect(!asiana.contains("Zorblax") && !asiana.contains("edit"))
    #expect(!all.contains("ignored") && !all.contains("More December"))
    #expect(visit.links.map(\.url.absoluteString) == ["https://news.example.com/asiana", "https://sport.example.com/cup"])
}

@Test func healthTopicsFromMedlinePlus() async throws {
    let fake = FakeWeb()
    fake.answers["https://wsearch.nlm.nih.gov/ws/query"] = #"""
    <?xml version="1.0" encoding="UTF-8"?><nlmSearchResult><list num="1"><document rank="0" url="https://medlineplus.gov/asthma.html">
    <content name="title">&lt;span class="qt0"&gt;Asthma&lt;/span&gt;</content>
    <content name="FullSummary">&lt;p&gt;Asthma is a chronic disease that affects your airways.&lt;/p&gt;&lt;ul&gt;&lt;li&gt;Wheezing&lt;/li&gt;&lt;/ul&gt;</content>
    </document></list></nlmSearchResult>
    """#
    var visit = WebVisit()
    let text = try await visit.run("web_search", ["source": "health", "query": "asthma"], on: fake.web)
    #expect(text.contains("[1] Asthma https://medlineplus.gov/asthma.html\nAsthma is a chronic disease that affects your airways.\n- Wheezing"))
    #expect(visit.signed("").contains("MedlinePlus.gov"))
}

@Test func holidaysAndRatesNeedCodes() async throws {
    let fake = FakeWeb()
    fake.answers["https://date.nager.at/api/v3/PublicHolidays/2027/FR"] = #"[{"date":"2027-01-01","localName":"Jour de l'an","name":"New Year's Day","global":true,"counties":null},{"date":"2027-12-26","localName":"Saint-Étienne","name":"St. Stephen's Day","global":false,"counties":["FR-57","FR-67","FR-68"]}]"#
    var visit = WebVisit()
    let days = try await visit.run("public_holidays", ["country": "fr", "year": "2027"], on: fake.web)
    #expect(days.contains("2027-01-01 Jour de l'an (New Year's Day)") && days.contains("only in FR-57, FR-67, FR-68"))
    #expect(try await visit.run("public_holidays", ["country": "France"], on: fake.web).contains("two-letter code"))
    #expect(try await visit.run("currency", ["from": "euros"], on: fake.web).contains("three-letter codes"))
}

@Test func markupKeepsTheText() {
    #expect(Markup.text("<p>A &amp; B&#160;&#x2014; <b>c</b></p><ul><li>one</li><li>two</li></ul><style>x{}</style>") == "A & B — c\n- one\n- two")
}

/// The real services, when LISA_WEB_TEST is set: each answers as this app expects, and robots.txt refuses what it should.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LISA_WEB_TEST"] != nil))
func liveWeb() async throws {
    var visit = WebVisit()
    func run(_ tool: String, _ arguments: [String: String], expecting expected: String) async throws -> String {
        _ = visit.start("")
        let result = try await visit.run(tool, arguments, on: .live)
        print("== \(tool) \(arguments)\n\(result.prefix(700))\n")
        // A service that sheds load, as MusicBrainz does at times, is not this app's fault: the model is told to look elsewhere.
        if result.contains("The service is busy") { print("⚠️ \(tool) \(arguments) was busy"); return result }
        #expect(result.contains(expected), "\(tool) \(arguments)")
        return result
    }
    _ = try await run("web_search", ["source": "wikipedia", "query": "Swift programming language", "language": "en"], expecting: "] Swift")
    let swift = try #require(visit.links.firstIndex { $0.url.absoluteString == "https://en.wikipedia.org/wiki/Swift_(programming_language)" })
    _ = try await run("web_open", ["number": "\(swift + 1)"], expecting: "Chris Lattner")
    _ = try await run("web_search", ["source": "wikipedia", "query": "Union européenne", "language": "fr"], expecting: "] Union européenne")
    _ = try await run("web_search", ["source": "facts", "query": "Oppenheimer 2023 film"], expecting: "Christopher Nolan")
    _ = try await run("web_search", ["source": "facts", "query": "Marseille", "language": "fr"], expecting: "population")
    _ = try await run("web_search", ["source": "news", "query": ""], expecting: "World events")
    _ = try await run("web_search", ["source": "dictionary", "query": "serendipity"], expecting: "] serendipity")
    _ = try await run("web_search", ["source": "travel", "query": "Lisbonne", "language": "fr"], expecting: "] Lisbonne")
    _ = try await run("web_search", ["source": "recipes", "query": "ratatouille"], expecting: "Cookbook:Ratatouille")
    _ = try await run("web_search", ["source": "health", "query": "asthma"], expecting: "Asthma")
    _ = try await run("web_search", ["source": "health", "query": "diabetes", "language": "es"], expecting: "Diabetes")
    _ = try await run("web_search", ["source": "medicines", "query": "ibuprofen"], expecting: "indications and usage")
    _ = try await run("web_search", ["source": "science", "query": "attention is all you need"], expecting: "Attention Is All You Need")
    _ = try await run("web_search", ["source": "medical_research", "query": "metformin aging"], expecting: "PMID")
    _ = try await run("web_search", ["source": "books", "query": "Les Misérables"], expecting: "Hugo")
    _ = try await run("web_search", ["source": "music", "query": "Daft Punk"], expecting: "Daft Punk")
    _ = try await run("web_search", ["source": "code", "query": "requests"], expecting: "PyPI package requests")
    _ = try await run("weather", ["place": "Vitrolles"], expecting: "european_aqi")
    _ = try await run("currency", ["from": "EUR", "to": "USD", "amount": "100"], expecting: "100 EUR = ")
    _ = try await run("public_holidays", ["country": "FR", "year": "2027"], expecting: "2027-07-14")
    // Stack Overflow's robots.txt lets no program in; a link the user gives is the user's choice.
    await #expect(throws: WebError.self) { try await Web.live.read(URL(string: "https://stackoverflow.com/questions/70586562")!, false) }
}

@Test func longPagesKeepTheirStartAndWhatTheQuestionLooksFor() {
    let filler = String(repeating: "Lorem ipsum dolor sit amet. ", count: 20)
    let page = (["Lyon is a city in France."] + (1...30).map { "Part \($0). \(filler)" } + ["The population of Lyon was 522,000 in 2021."]
        + (31...40).map { "Part \($0). \(filler)" }).joined(separator: "\n\n")
    let short = WebVisit.focus(page, on: WebVisit.words("What is the population of Lyon?"), most: 2_000)
    #expect(short.count <= 2_100)
    #expect(short.hasPrefix("Lyon is a city in France."))
    #expect(short.contains("The population of Lyon was 522,000 in 2021.") && short.contains("…"))
    #expect(WebVisit.focus("Short page.", on: [], most: 2_000) == "Short page.")
}
