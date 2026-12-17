import Foundation
import WebKit

/// What went wrong on the web, in words for the model or the user.
public struct WebError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A page as the model reads it.
public struct WebPage: Codable, Equatable, Sendable {
    public struct Link: Codable, Equatable, Sendable {
        public var title: String, url: URL
        public init(title: String, url: URL) { (self.title, self.url) = (title, url) }
    }
    public var title: String, url: URL, text: String
    public var links: [Link] = []
    public init(title: String, url: URL, text: String, links: [Link] = []) { (self.title, self.url, self.text, self.links) = (title, url, text, links) }
}

/// How the app reaches the web. Searches go through the official interfaces of a few services; pages open in WebKit.
public struct Web: Sendable {
    /// The answer of a service's interface.
    public var fetch: @Sendable (URL) async throws -> Data
    /// A page, and whether the user gave its address: the others open only where their site's robots.txt lets Lisa in.
    public var read: @Sendable (URL, Bool) async throws -> WebPage
    public init(fetch: @escaping @Sendable (URL) async throws -> Data, read: @escaping @Sendable (URL, Bool) async throws -> WebPage) {
        (self.fetch, self.read) = (fetch, read)
    }

    public static let live = Web { try await WebServices.shared.fetch($0) } read: { try await PageReader.shared.read($0, given: $1) }

    static let product = "Lisa/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")"
    /// Says who asks, and where to complain.
    static let agent = "\(product) (https://github.com/agnosticeng/lisa-ui)"

    /// Public addresses only, over https: never this Mac or its network.
    public static func address(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true), ["http", "https"].contains(parts.scheme?.lowercased()),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 80 || parts.port == 443,
              let host = parts.host?.lowercased().trimmingCharacters(in: ["."]), host.contains("."), !host.contains(":"),
              // A name whose last part is a number is an IP address.
              let last = host.split(separator: ".").last, !last.allSatisfy(\.isNumber), !last.hasPrefix("0x"),
              !["local", "localhost", "internal", "lan", "home", "arpa", "test"].contains(String(last))
        else { return nil }
        parts.scheme = "https"
        parts.port = nil
        return parts.url
    }
}

/// The calls to the services, within the rates they ask for.
actor WebServices {
    static let shared = WebServices()
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": Web.agent]
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()
    private var robots: [String: Robots] = [:]
    /// The time between two requests that some services ask for, and when each may be asked next.
    private static let spacing: [String: Duration] = ["export.arxiv.org": .seconds(3), "musicbrainz.org": .milliseconds(1500), "eutils.ncbi.nlm.nih.gov": .milliseconds(340)]
    private var next: [String: ContinuousClock.Instant] = [:]

    func fetch(_ url: URL) async throws -> Data {
        for last in [false, false, true] {
            if let host = url.host(), let spacing = Self.spacing[host] {
                let turn = max(next[host] ?? .now, .now)
                next[host] = turn + spacing
                try await Task.sleep(until: turn)
            }
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return data }
            if status == 404 { throw WebError("Not found.") }
            guard status == 429 || status == 503, !last else { throw WebError(status == 429 || status == 503 ? "The service is busy. Try another source." : "The service answered with error \(status).") }
            // A busy service may say when to come back.
            let after = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init) ?? (status == 429 ? 5 : 2)
            try await Task.sleep(for: .seconds(min(max(after, 1), 5)))
        }
        throw WebError("The service is busy.")
    }
    /// Whether the site lets Lisa read the page (RFC 9309): yes without a robots.txt, no if it cannot be asked.
    func allows(_ url: URL) async throws -> Bool {
        guard let host = url.host(), let file = URL(string: "https://\(host)/robots.txt") else { return false }
        if robots[host] == nil {
            guard let (data, response) = try? await session.data(from: file), let status = (response as? HTTPURLResponse)?.statusCode else {
                try Task.checkCancellation()
                return false
            }
            guard status < 500 else { return false }
            robots[host] = Robots(status == 200 ? String(decoding: data.prefix(500_000), as: UTF8.self) : "")
        }
        return robots[host]!.allows(url)
    }
}

/// The rules of a robots.txt for Lisa, or those for everyone when it does not name her.
struct Robots: Sendable {
    private var rules: [(allow: Bool, path: String)] = []
    init(_ text: String) {
        var groups: [(agents: [String], rules: [(Bool, String)])] = [], naming = false
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.prefix { $0 != "#" }.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map { String($0).trimmed }
            guard parts.count == 2 else { continue }
            switch parts[0].lowercased() {
            case "user-agent":
                if !naming { groups.append(([], [])) }
                groups[groups.count - 1].agents.append(parts[1].lowercased())
                naming = true
            case "allow", "disallow":
                naming = false
                if !groups.isEmpty, !parts[1].isEmpty { groups[groups.count - 1].rules.append((parts[0].lowercased() == "allow", parts[1])) }
            case "content-signal":
                // A site's wish on the use of its pages as input to a model.
                naming = false
                if !groups.isEmpty, parts[1].lowercased().contains(#/ai-input\s*=\s*no/#) { groups[groups.count - 1].rules.append((false, "/*")) }
            default: break
            }
        }
        let named = groups.filter { $0.agents.contains("lisa") }
        rules = (named.isEmpty ? groups.filter { $0.agents.contains("*") } : named).flatMap(\.rules).map { (allow: $0.0, path: $0.1) }
    }
    /// The longest rule that matches decides; between equals, the one that allows.
    func allows(_ url: URL) -> Bool {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        let path = (parts?.percentEncodedPath.isEmpty == false ? parts!.percentEncodedPath : "/") + (parts?.percentEncodedQuery.map { "?\($0)" } ?? "")
        let matching = rules.filter { Self.matches(path, $0.path) }
        guard let longest = matching.map(\.path.count).max() else { return true }
        return matching.contains { $0.allow && $0.path.count == longest }
    }
    /// A rule matches from the start of the path; * stands for any characters, and a final $ for the end.
    private static func matches(_ path: String, _ rule: String) -> Bool {
        let whole = rule.hasSuffix("$"), body = whole ? String(rule.dropLast()) : rule
        let pattern = "^" + body.split(separator: "*", omittingEmptySubsequences: false).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: ".*") + (whole ? "$" : "")
        return path.range(of: pattern, options: .regularExpression) != nil
    }
}

/// Opens one page at a time in a WebKit view nobody sees, which keeps no cookies, and takes its text.
@MainActor final class PageReader: NSObject, WKNavigationDelegate {
    static let shared = PageReader()
    private var view: WKWebView?
    private var given = false
    private var loaded = false
    private var failure: Error?

    func read(_ url: URL, given: Bool) async throws -> WebPage {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.applicationNameForUserAgent = Web.agent
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: configuration)
        self.view?.stopLoading()
        self.view = view
        (self.given, loaded, failure) = (given, false, nil)
        view.navigationDelegate = self
        defer { view.stopLoading(); if self.view === view { self.view = nil } }
        view.load(URLRequest(url: url, timeoutInterval: 25))
        let start = ContinuousClock.now
        while true {
            try await Task.sleep(for: .milliseconds(100))
            guard self.view === view else { throw CancellationError() }
            if let failure { throw failure }
            let waited = ContinuousClock.now - start
            guard loaded || waited > .seconds(20) else { continue }
            let page = try await Self.page(in: view)
            // A page may write its text after it loads.
            if page.text.count > 400 || waited > .seconds(20) || (!page.text.isEmpty && waited > .seconds(6)) {
                guard !page.text.isEmpty else { throw WebError("The page has no text to read. It may need a login.") }
                return page
            }
        }
    }

    static func page(in view: WKWebView) async throws -> WebPage {
        guard let json = try await view.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String else { throw WebError("The page cannot be read.") }
        return try JSONDecoder().decode(WebPage.self, from: Data(json.utf8))
    }
    /// The main part of the page. Links to other sites come first: they are what a page adds to a search.
    private static let script = """
        const clean = text => (text || '').replace(/\\s+/g, ' ').trim();
        // The narrowest part that holds the text: an article within the main part, which also holds menus.
        const parts = ['#mw-content-text', 'article', '[itemprop="articleBody"]', '[role="main"]', 'main', '#content']
            .flatMap(selector => Array.from(document.querySelectorAll(selector)));
        const body = parts.find(part => part.innerText.length > 400) || document.body;
        const seen = new Set([location.href.split('#')[0]]), here = [], away = [];
        for (const a of body ? body.querySelectorAll('a[href]') : []) {
            const url = a.href.split('#')[0], title = clean(a.innerText).slice(0, 120);
            if (!/^https?:/.test(url) || title.length < 4 || seen.has(url)) continue;
            seen.add(url);
            (a.hostname === location.hostname ? here : away).push({title, url});
        }
        const text = (body ? body.innerText : '').replace(/[ \\t]+/g, ' ').replace(/\\n\\s*\\n+/g, '\\n\\n').trim();
        return JSON.stringify({title: clean(document.title).slice(0, 200), url: location.href, text: text.slice(0, 20000),
            links: away.slice(0, 20).concat(here.slice(0, 20))});
        """

    // Redirects come through here too.
    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let frame = action.targetFrame else { return .cancel }
        guard frame.isMainFrame else { return .allow }
        guard let url = action.request.url, let address = Web.address(url) else { refuse(view, "This address is not a public web page."); return .cancel }
        if given { return .allow }
        guard (try? await WebServices.shared.allows(address)) == true else {
            refuse(view, "\(address.host() ?? "The site") does not let programs read this page. Use another source.")
            return .cancel
        }
        return .allow
    }
    func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        let status = (response.response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400 { refuse(view, "The page answered with error \(status)."); return .cancel }
        let type = response.response.mimeType ?? ""
        if type.hasPrefix("text/") || type.contains("html") || type.contains("json") { return .allow }
        refuse(view, "This link is a file (\(type)), not a page.")
        return .cancel
    }
    private func refuse(_ view: WKWebView, _ why: String) { if view === self.view, !loaded { failure = WebError(why) } }
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { if view === self.view { loaded = true } }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { fail(view, error) }
    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { fail(view, error) }
    private func fail(_ view: WKWebView, _ error: any Error) { if view === self.view, failure == nil, !loaded { failure = error } }
}
