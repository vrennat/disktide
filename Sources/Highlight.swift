import Foundation

// A small line-based highlighter for previews: comments, strings, numbers and
// keywords. It does not parse, so unusual syntax can be colored wrong.

enum Ink: Equatable, Sendable, Codable {
    case plain, comment, string, number, keyword, heading
}

struct Span: Equatable, Sendable, Codable {
    var text: String
    var ink: Ink
}

struct Syntax {
    var lineComments: [String] = []
    var block: (open: String, close: String)? = nil
    var quotes: Set<Character> = []
    var keywords: Set<String> = []
    var markdown = false

    private static func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }

    private static let slashKeywords = words("""
        actor as async await auto bool break case catch char class const continue crate def default defer delete do \
        double dyn else enum export extends extension extern false final float fn for from func function go guard if \
        impl implements import in init inout int interface is let long loop match mod move mut new nil null of \
        override package private protocol pub public ref return self Self short static struct super switch this throw \
        throws trait true try type typealias typeof undefined union unsafe unsigned use var void where while yield
        """)
    private static let hashKeywords = words("""
        and as assert async await begin break case class continue def del do done elif else elsif end esac except \
        export False false fi finally for from function global if import in is lambda local module None nil not or \
        pass raise require return self then True true try until when while with yield
        """)
    private static let sqlKeywords = words("""
        select from where insert into values update set delete create table index view drop alter join left right \
        inner outer on group by order having limit and or not null primary key foreign references as distinct union
        """)

    init(extension ext: String, name: String) {
        switch ext.lowercased() {
        case "swift", "rs", "c", "h", "cc", "cpp", "hpp", "m", "mm", "go", "java", "kt", "cs", "js", "jsx", "mjs",
             "cjs", "ts", "tsx", "zig", "scala", "dart", "proto", "glsl", "wgsl", "metal", "jsonc", "php":
            lineComments = ["//"]
            block = ("/*", "*/")
            // Single quotes mark lifetimes in Rust and have no use in Swift.
            quotes = ["rs", "swift"].contains(ext.lowercased()) ? ["\""] : ["\"", "'", "`"]
            keywords = Self.slashKeywords
        case "css", "scss", "less":
            block = ("/*", "*/")
            quotes = ["\"", "'"]
        case "py", "rb", "sh", "bash", "zsh", "fish", "pl", "r", "toml", "yaml", "yml", "conf", "cfg", "ini",
             "env", "cmake", "nix", "tf", "mk":
            lineComments = ["#"]
            quotes = ["\"", "'"]
            keywords = Self.hashKeywords
        case "sql":
            lineComments = ["--"]
            block = ("/*", "*/")
            quotes = ["'", "\""]
            keywords = Self.sqlKeywords
        case "lua":
            lineComments = ["--"]
            quotes = ["\"", "'"]
            keywords = Self.hashKeywords
        case "json", "jsonl":
            quotes = ["\""]
            keywords = ["true", "false", "null"]
        case "html", "htm", "xml", "svg", "plist":
            block = ("<!--", "-->")
            quotes = ["\""]
        case "md", "markdown":
            markdown = true
        default:
            if ["Makefile", "Dockerfile", "Gemfile", "Rakefile", "Brewfile", ".gitignore", ".zshrc", ".bashrc"].contains(name) {
                lineComments = ["#"]
                quotes = ["\"", "'"]
                keywords = Self.hashKeywords
            }
        }
    }

    // Block comments and code fences carry from one line to the next.
    func highlight(_ lines: [String]) -> [[Span]] {
        var inBlock = false
        var fenced = false
        return lines.map { line in
            if markdown {
                if line.hasPrefix("```") {
                    fenced.toggle()
                    return [Span(text: line, ink: .comment)]
                }
                if fenced { return [Span(text: line, ink: .string)] }
                if line.hasPrefix("#") { return [Span(text: line, ink: .heading)] }
                if line.hasPrefix(">") { return [Span(text: line, ink: .comment)] }
                return [Span(text: line, ink: .plain)]
            }
            return scan(Array(line), &inBlock)
        }
    }

    private func scan(_ chars: [Character], _ inBlock: inout Bool) -> [Span] {
        var spans = [Span]()
        func add(_ range: Range<Int>, _ ink: Ink) {
            guard !range.isEmpty else { return }
            let text = String(chars[range])
            if spans.last?.ink == ink { spans[spans.count - 1].text += text }
            else { spans.append(Span(text: text, ink: ink)) }
        }
        func starts(_ token: String, at index: Int) -> Bool {
            var i = index
            for c in token {
                guard i < chars.count, chars[i] == c else { return false }
                i += 1
            }
            return true
        }
        var i = 0
        while i < chars.count {
            let start = i
            if let block, inBlock || starts(block.open, at: i) {
                if !inBlock { i += block.open.count }
                inBlock = true
                while i < chars.count {
                    if starts(block.close, at: i) {
                        i += block.close.count
                        inBlock = false
                        break
                    }
                    i += 1
                }
                add(start..<i, .comment)
                continue
            }
            // "#" also appears inside words, as in ${#name}.
            if lineComments.contains(where: { starts($0, at: i) })
                && !(chars[i] == "#" && i > 0 && !chars[i - 1].isWhitespace) {
                add(i..<chars.count, .comment)
                break
            }
            let c = chars[i]
            if quotes.contains(c) {
                i += 1
                while i < chars.count, chars[i] != c { i += chars[i] == "\\" ? 2 : 1 }
                i = min(chars.count, i + 1)
                add(start..<i, .string)
            } else if c.isLetter || c == "_" {
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { i += 1 }
                add(start..<i, keywords.contains(String(chars[start..<i])) ? .keyword : .plain)
            } else if c.isNumber {
                i += 1   // Not every numeral is a hex digit, so always move on.
                while i < chars.count, chars[i].isHexDigit || "._xob".contains(chars[i]) { i += 1 }
                add(start..<i, .number)
            } else {
                i += 1
                add(start..<i, .plain)
            }
        }
        return spans
    }
}
