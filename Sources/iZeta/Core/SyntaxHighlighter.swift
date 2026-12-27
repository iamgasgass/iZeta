import Foundation

/// Colorazione della sintassi: divide il testo in parole chiave, stringhe, commenti, numeri e tag.
struct SyntaxHighlighter {
    enum Token: CaseIterable { case comment, string, keyword, number, type, tag, attribute, function }

    enum Language {
        case swift, cLike, java, javascript, python, ruby, shell, go, rust, php, sql, lua, markup, css, json, yaml, ini, plain
    }

    let language: Language
    private let rules: [(Token, NSRegularExpression, Int)]
    private let spanRule: NSRegularExpression?
    private let spanTokens: [Token]

    static func language(for url: URL) -> Language {
        switch url.pathExtension.lowercased() {
        case "swift": return .swift
        case "c", "h", "m", "mm", "cpp", "hpp", "cc", "cxx", "hh", "cs", "scala", "dart", "x", "xm", "logos", "glsl", "metal": return .cLike
        case "java", "kt", "kts", "gradle", "groovy", "smali": return .java
        case "js", "mjs", "cjs", "ts", "tsx", "jsx", "vue", "svelte": return .javascript
        case "py", "pyw": return .python
        case "rb": return .ruby
        case "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd", "makefile", "cmake", "dockerfile": return .shell
        case "go": return .go
        case "rs": return .rust
        case "php": return .php
        case "sql": return .sql
        case "lua": return .lua
        case "html", "htm", "xhtml", "xml", "svg", "plist", "entitlements", "mobileprovision", "xib", "storyboard", "strings", "rss": return .markup
        case "css", "scss", "sass", "less": return .css
        case "json", "geojson", "jsonl", "ndjson": return .json
        case "yml", "yaml", "toml": return .yaml
        case "ini", "cfg", "conf", "properties", "env", "gitignore", "control", "list": return .ini
        case "":
            switch url.lastPathComponent.lowercased() {
            case "makefile", "dockerfile", "preinst", "postinst", "prerm", "postrm", "extrainst_": return .shell
            case "control": return .ini
            default: return .plain
            }
        default: return .plain
        }
    }

    private static let common = "if else for while do switch case default break continue return true false null try catch finally throw new class struct enum static public private protected import package interface extends implements void int char bool boolean float double long short unsigned signed const"

    private static func keywords(_ l: Language) -> String {
        switch l {
        case .swift: return "actor any as associatedtype async await borrowing break case catch class consuming continue convenience default defer deinit didSet do dynamic else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let macro mutating nil nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private protocol public repeat required rethrows return self Self set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet yield"
        case .cLike: return common + " auto extern goto inline namespace register restrict sizeof template this typedef typename union using virtual volatile nullptr nil self super id instancetype YES NO NULL override operator delete async await var let final readonly foreach in is as out ref string object"
        case .java: return common + " abstract assert byte final instanceof native super synchronized this throws transient volatile var val fun when object companion data sealed override internal lateinit init by in is as def"
        case .javascript: return common + " async await debugger delete export from function in instanceof let of super this typeof undefined var with yield type readonly declare namespace as any string number unknown never keyof abstract"
        case .python: return "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return True try while with yield self case"
        case .ruby: return "alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield require attr_accessor attr_reader"
        case .shell: return "if then else elif fi for while until do done case esac function in return exit export local readonly set unset echo source alias shift trap eval exec test cd param begin process end foreach goto call rem"
        case .go: return "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var nil true false iota string int bool byte rune error float64 int64 uint"
        case .rust: return "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"
        case .php: return common + " abstract and array as clone declare echo elseif endif endforeach endwhile final fn foreach function global goto include include_once instanceof insteadof isset list match namespace or print require require_once trait unset use var xor yield"
        case .sql: return "select from where insert into values update set delete create table view index trigger drop alter add column primary key foreign references not null unique default check and or in is like between exists join inner left right outer full on as order by group having limit offset union all distinct case when then else end begin commit rollback pragma integer text real blob varchar int asc desc if"
        case .lua: return "and break do else elseif end false for function goto if in local nil not or repeat return then true until while"
        case .json, .yaml: return "true false null yes no on off"
        case .css: return "important inherit initial unset auto none"
        case .markup, .ini, .plain: return ""
        }
    }

    init(language: Language) {
        self.language = language
        var list: [(Token, String, NSRegularExpression.Options, Int)] = []
        let dq = #""(?:\\.|[^"\\\n])*""#, sq = #"'(?:\\.|[^'\\\n])*'"#
        let block = #"/\*[\s\S]*?(?:\*/|\z)"#, line = #"//[^\n]*"#, hash = #"(?<![\w$&{])#[^\n]*"#
        // l'ordine conta: vince la prima regola che copre un punto del testo
        switch language {
        case .markup:
            list = [(.comment, #"<!--[\s\S]*?(?:-->|\z)"#, [], 0), (.string, #"(?<==)\s*(?:"[^"]*"|'[^']*')"#, [], 0),
                    (.tag, #"</?[A-Za-z_!?][\w:.-]*|/?\??>"#, [], 0), (.attribute, #"\b[\w:.-]+(?==["'])"#, [], 0), (.number, #"&#?\w+;"#, [], 0)]
        case .json:
            list = [(.attribute, dq + #"(?=\s*:)"#, [], 0), (.string, dq, [], 0)]
        case .yaml:
            list = [(.comment, hash, [], 0), (.attribute, #"^[ \t-]*([\w.\-/"']+)(?=\s*[:=])"#, [.anchorsMatchLines], 1), (.tag, #"^\s*\[[^\]\n]*\]"#, [.anchorsMatchLines], 0),
                    (.string, dq, [], 0), (.string, sq, [], 0)]
        case .ini:
            list = [(.comment, #"^\s*[#;][^\n]*"#, [.anchorsMatchLines], 0), (.tag, #"^\s*\[[^\]\n]*\]"#, [.anchorsMatchLines], 0),
                    (.attribute, #"^\s*([\w.\- ]+?)(?=\s*[:=])"#, [.anchorsMatchLines], 1), (.string, dq, [], 0)]
        case .css:
            list = [(.comment, block, [], 0), (.string, dq, [], 0), (.string, sq, [], 0), (.attribute, #"[\w-]+(?=\s*:[^{}\n]*;)"#, [], 0),
                    (.number, #"#[0-9A-Fa-f]{3,8}\b"#, [], 0), (.tag, #"[.#@&]?[\w-]+(?=[^;{}]*\{)"#, [], 0)]
        case .python:
            list = [(.string, #"\"\"\"[\s\S]*?(?:\"\"\"|\z)|'''[\s\S]*?(?:'''|\z)"#, [], 0), (.comment, hash, [], 0), (.string, dq, [], 0), (.string, sq, [], 0), (.attribute, #"@[\w.]+"#, [], 0)]
        case .ruby, .shell:
            list = [(.comment, hash, [], 0), (.string, #""(?:\\[\s\S]|[^"\\])*""#, [], 0), (.string, #"'[^']*'"#, [], 0), (.attribute, #"\$\{?[\w@*#?]+\}?|:\w+"#, [], 0)]
        case .sql:
            list = [(.comment, #"--[^\n]*"#, [], 0), (.comment, block, [], 0), (.string, #"'(?:''|[^'])*'"#, [], 0), (.attribute, dq, [], 0)]
        case .lua:
            list = [(.comment, #"--\[\[[\s\S]*?(?:\]\]|\z)|--[^\n]*"#, [], 0), (.string, dq, [], 0), (.string, sq, [], 0), (.string, #"\[\[[\s\S]*?\]\]"#, [], 0)]
        case .swift:
            list = [(.string, #"\"\"\"[\s\S]*?(?:\"\"\"|\z)"#, [], 0), (.comment, line, [], 0), (.comment, block, [], 0), (.string, dq, [], 0), (.attribute, #"[@#]\w+"#, [], 0)]
        case .javascript, .go:
            list = [(.comment, line, [], 0), (.comment, block, [], 0), (.string, dq, [], 0), (.string, sq, [], 0), (.string, #"`(?:\\.|[^`\\])*`"#, [.dotMatchesLineSeparators], 0), (.attribute, #"@\w+"#, [], 0)]
        case .php:
            list = [(.comment, line, [], 0), (.comment, block, [], 0), (.comment, #"(?<!\w)#(?!\[)[^\n]*"#, [], 0), (.string, dq, [], 0), (.string, sq, [], 0), (.attribute, #"\$\w+"#, [], 0)]
        case .cLike, .java, .rust:
            list = [(.comment, line, [], 0), (.comment, block, [], 0), (.string, dq, [], 0), (.string, #"'(?:\\.|[^'\\\n])'"#, [], 0),
                    (.attribute, #"^\s*#\s*\w+|@\w+|%\w+"#, [.anchorsMatchLines], 0)]
        case .plain: list = []
        }
        let words = Self.keywords(language).split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
        if !words.isEmpty {
            list.append((.keyword, #"(?<![\w.$-])(?:"# + words.joined(separator: "|") + #")(?![\w-])"#, language == .sql ? [.caseInsensitive] : [], 0))
        }
        if ![.markup, .plain, .ini].contains(language) {
            list.append((.number, #"(?<![\w.])(?:0x[0-9A-Fa-f_]+|0b[01_]+|-?\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\w*"#, [], 0))
        }
        if [.swift, .cLike, .java, .javascript, .python, .rust, .go, .php, .ruby].contains(language) {
            list.append((.type, #"\b[A-Z]\w*[a-z]\w*\b"#, [], 0))
            list.append((.function, #"\b[a-z_]\w*(?=\()"#, [], 0))
        }
        // commenti e stringhe in un'unica espressione, letta da sinistra a destra: così un "//" dentro una
        // stringa non nasconde il commento vero che segue sulla stessa riga
        let spans = list.filter { $0.0 == .comment || $0.0 == .string }
        let joined = spans.map { _, p, o, _ -> String in
            let flags = (o.contains(.anchorsMatchLines) ? "m" : "") + (o.contains(.dotMatchesLineSeparators) ? "s" : "")
            return flags.isEmpty ? "(\(p))" : "((?\(flags):\(p)))"
        }.joined(separator: "|")
        spanRule = spans.isEmpty ? nil : try? NSRegularExpression(pattern: joined)
        spanTokens = spans.map(\.0)
        rules = list.filter { $0.0 != .comment && $0.0 != .string }.compactMap { t, p, o, g in (try? NSRegularExpression(pattern: p, options: o)).map { (t, $0, g) } }
    }

    /// Porzioni colorate di `range`, in ordine e senza sovrapposizioni.
    func tokens(in text: String, range: NSRange? = nil) -> [(NSRange, Token)] {
        let ns = text as NSString
        let area = range ?? NSRange(location: 0, length: ns.length)
        guard area.length > 0, !rules.isEmpty else { return [] }
        var spans: [(NSRange, Token, Int)] = []
        for (i, r) in rules.enumerated() {
            r.1.enumerateMatches(in: text, range: area) { m, _, _ in
                guard let m else { return }
                let q = m.range(at: r.2)
                if q.location != NSNotFound, q.length > 0 { spans.append((q, r.0, i)) }
            }
        }
        spans.sort { a, b in
            if a.0.location != b.0.location { return a.0.location < b.0.location }
            return a.2 < b.2
        }
        var out: [(NSRange, Token)] = []
        var end = area.location
        var blocked: [NSRange] = []
        spanRule?.enumerateMatches(in: text, range: area) { m, _, _ in
            guard let m, m.range.length > 0, let i = spanTokens.indices.first(where: { m.range(at: $0 + 1).location != NSNotFound }) else { return }
            blocked.append(m.range)
            out.append((m.range, spanTokens[i]))
        }
        // indice della porzione, per cambiare colore alle chiavi JSON senza ripercorrere l'elenco
        let spanCount = out.count
        var b = 0
        for s in spans {
            if s.0.location < end { continue }
            while b < blocked.count, NSMaxRange(blocked[b]) <= s.0.location { b += 1 }
            if b < blocked.count, NSIntersectionRange(blocked[b], s.0).length > 0 {
                // la chiave di un JSON è una stringa: qui vince l'attributo
                guard language == .json, s.1 == .attribute, blocked[b] == s.0 else { continue }
                if b < spanCount { out[b].1 = .attribute }
                end = NSMaxRange(s.0)
                continue
            }
            out.append((s.0, s.1))
            end = NSMaxRange(s.0)
        }
        return out.sorted { $0.0.location < $1.0.location }
    }
}
