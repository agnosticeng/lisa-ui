import SwiftUI

/// Colors code with one pattern per family of languages: comments, strings, numbers, then words. It does not parse, so
/// unusual syntax can be colored wrong, but the text itself never changes.
enum Highlight {
    enum Token: CaseIterable { case comment, string, number, keyword, type, call }

    static func color(_ code: String, language: String) -> AttributedString {
        // Very long blocks stay plain: a reply is colored again each time it grows.
        guard let family = family(language), code.utf16.count < 30_000 else { return AttributedString(code) }
        let source = code as NSString
        var result = AttributedString(), end = 0
        for match in family.pattern.matches(in: code, range: NSRange(location: 0, length: source.length)) {
            guard let token = token(match, source, family) else { continue }
            result += AttributedString(source.substring(with: NSRange(location: end, length: match.range.location - end)))
            var piece = AttributedString(source.substring(with: match.range))
            piece.foregroundColor = colors[token]
            result += piece
            end = NSMaxRange(match.range)
        }
        return result + AttributedString(source.substring(from: end))
    }

    private static func token(_ match: NSTextCheckingResult, _ source: NSString, _ family: Family) -> Token? {
        for (group, token) in [(1, Token.comment), (2, .string), (3, .number)] where match.range(at: group).location != NSNotFound { return token }
        let word = source.substring(with: match.range), next = NSMaxRange(match.range)
        // A member may be named like a keyword: x.default, x.type.
        let member = match.range.location > 0 && source.character(at: match.range.location - 1) == UInt16(UInt8(ascii: "."))
        if !member, family.keywords.contains(family.ignoresCase ? word.lowercased() : word) || "@#<".contains(word.first!) { return .keyword }
        if next < source.length, source.character(at: next) == UInt16(UInt8(ascii: "(")) { return .call }
        return word.first!.isUppercase && !family.ignoresCase ? .type : nil
    }

    private struct Family {
        let pattern: NSRegularExpression
        let keywords: Set<String>
        var ignoresCase = false

        init(comment: String, strings: String = #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"#, word: String = #"[@#]?[A-Za-z_]\w*"#, keywords: String, ignoresCase: Bool = false) {
            // Open comments and triple quotes run to the end: the rest may still be on its way.
            pattern = try! NSRegularExpression(pattern: "(\(comment))|(\"\"\"[\\s\\S]*?(?:\"\"\"|\\z)|\(strings))|(\\b\\d[\\w.]*)|\(word)", options: .anchorsMatchLines)
            self.keywords = Set(keywords.split(separator: " ").map(String.init))
            self.ignoresCase = ignoresCase
        }
    }

    private static let common = "if else for while do return break continue switch case default in is as try catch throw import class struct enum static const let var func function true false null nil async await new public private protected "
    private static let c = Family(
        comment: #"//.*$|/\*[\s\S]*?(?:\*/|\z)"#, strings: #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])+'(?!\w)|`(?:\\.|[^`\\])*`"#,
        keywords: common + "guard defer extension protocol init self Self super some any where throws rethrows inout mutating override final lazy weak typealias associatedtype subscript actor nonisolated internal fileprivate open repeat fallthrough int char float double void long short unsigned signed bool auto sizeof typedef union extern inline volatile goto register template typename namespace using virtual friend operator delete this nullptr constexpr noexcept fn mut pub impl trait mod use crate match loop move ref dyn unsafe type interface package go chan map range select string byte rune error extends implements export from of typeof instanceof undefined yield finally val fun object when data sealed companion abstract boolean")
    private static let hash = Family(
        comment: #"(?<![\w$&{])#.*$"#, word: #"[@]?[A-Za-z_]\w*"#,
        keywords: common + "def elif except finally raise from with lambda pass global nonlocal yield del and or not None True False self assert match begin end module require unless until then elsif rescue ensure puts attr_accessor fi done esac echo export local source exit cd set sudo eval exec trap shift FROM RUN COPY CMD ENV WORKDIR EXPOSE ENTRYPOINT ARG")
    private static let dash = Family(
        comment: #"--.*$|/\*[\s\S]*?(?:\*/|\z)"#,
        keywords: "select from where insert into values update set delete create table alter drop index view join left right inner outer full cross on as and or not null is in like between exists group by order having limit offset union all distinct case when then else end primary key foreign references default unique check constraint with recursive returning begin commit rollback asc desc cast over partition int integer bigint text varchar boolean date timestamp numeric serial true false local function if elseif for while do repeat until return nil break",
        ignoresCase: true)
    private static let markup = Family(
        comment: #"<!--[\s\S]*?(?:-->|\z)"#, strings: #"(?<==)(?:"[^"]*"|'[^']*')"#, word: #"</?[A-Za-z][\w:.-]*"#, keywords: "")

    private static func family(_ language: String) -> Family? {
        switch language.lowercased().split(separator: " ").first.map(String.init) ?? "" {
        case "", "text", "txt", "plain", "plaintext", "output", "console", "markdown", "md", "diff": nil
        case "python", "py", "ruby", "rb", "bash", "sh", "zsh", "fish", "shell", "yaml", "yml", "toml", "ini", "make", "makefile", "dockerfile", "docker", "r", "perl", "elixir", "julia", "cmake": hash
        case "sql", "postgresql", "mysql", "sqlite", "lua", "haskell", "hs": dash
        case "html", "xml", "svg", "vue": markup
        default: c
        }
    }

    /// A light and a dark value each, readable on the panel of a code block.
    private static let colors: [Token: Color] = [
        .comment: pair(0x6A737D, 0x8B949E), .string: pair(0xB3261E, 0xFF9E8A), .number: pair(0x1D4ED8, 0xD6C57E),
        .keyword: pair(0xA3248F, 0xFF7AB2), .type: pair(0x0B6E79, 0x7FD6E0), .call: pair(0x5B3CC4, 0xB9A3FF),
    ]
    private static func pair(_ light: Int, _ dark: Int) -> Color {
#if os(macOS)
        Color(nsColor: NSColor(name: nil) { look in
            let hex = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
#else
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
#endif
    }
    static func color(of token: Token) -> Color { colors[token]! }
}
