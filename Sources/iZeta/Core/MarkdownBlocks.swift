import Foundation

/// Struttura di un documento Markdown: titoli, elenchi, citazioni, codice, tabelle e paragrafi.
/// Lo stile dentro le righe (grassetto, collegamenti…) lo interpreta AttributedString.
enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case item(indent: Int, marker: String, text: String)
    case quote(String)
    case code(String)
    case table([[String]])
    case rule

    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n")
        var out: [MarkdownBlock] = []
        var open: [String] = []
        var i = 0

        func flush() {
            // righe consecutive formano un solo paragrafo; due spazi o "\" alla fine vanno a capo
            var text = ""
            for (n, l) in open.enumerated() {
                let hard = l.hasSuffix("  ") || l.hasSuffix("\\")
                text += trim(l.hasSuffix("\\") ? String(l.dropLast()) : l)
                if n + 1 < open.count { text += hard ? "\n" : " " }
            }
            if !text.isEmpty { out.append(.paragraph(text)) }
            open = []
        }

        while i < lines.count {
            let line = lines[i], t = trim(line)
            i += 1
            if t.isEmpty { flush(); continue }
            if let fence = ["```", "~~~"].first(where: { t.hasPrefix($0) }) {
                flush()
                var body: [String] = []
                while i < lines.count, !trim(lines[i]).hasPrefix(fence) { body.append(lines[i]); i += 1 }
                i += 1
                out.append(.code(body.joined(separator: "\n")))
                continue
            }
            // titolo sottolineato con "===" o "---"
            if !open.isEmpty, t.allSatisfy({ $0 == "=" }) || t.allSatisfy({ $0 == "-" }) {
                let text = open.map(trim).joined(separator: " ")
                open = []
                out.append(.heading(level: t.hasPrefix("=") ? 1 : 2, text: text))
                continue
            }
            if isRule(t) { flush(); out.append(.rule); continue }
            let hashes = t.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), t.count == hashes || t.dropFirst(hashes).first == " " {
                flush()
                var text = trim(String(t.dropFirst(hashes)))
                // cancelletti di chiusura facoltativi: "## Titolo ##"
                if let end = text.range(of: #"(^|\s)#+$"#, options: .regularExpression) { text = trim(String(text[..<end.lowerBound])) }
                out.append(.heading(level: hashes, text: text))
                continue
            }
            if t.hasPrefix(">") {
                flush()
                var body = [t]
                while i < lines.count, trim(lines[i]).hasPrefix(">") { body.append(trim(lines[i])); i += 1 }
                out.append(.quote(body.map { trim(String($0.drop { $0 == ">" || $0 == " " })) }.joined(separator: "\n")))
                continue
            }
            if let (marker, text) = listItem(t) {
                flush()
                var full = text
                // righe rientrate che continuano la voce
                while i < lines.count, lines[i].hasPrefix("  "), !trim(lines[i]).isEmpty, listItem(trim(lines[i])) == nil,
                      !trim(lines[i]).hasPrefix("```") {
                    full += " " + trim(lines[i])
                    i += 1
                }
                out.append(.item(indent: min(6, line.prefix { $0 == " " }.count / 2), marker: marker, text: full))
                continue
            }
            if t.contains("|"), i < lines.count, isTableSeparator(trim(lines[i])) {
                flush()
                var rows = [cells(t)]
                i += 1
                while i < lines.count, trim(lines[i]).contains("|") { rows.append(cells(trim(lines[i]))); i += 1 }
                let width = rows[0].count
                out.append(.table(rows.map { Array(($0 + Array(repeating: "", count: width)).prefix(width)) }))
                continue
            }
            // blocco rientrato di quattro spazi, solo se non continua un paragrafo
            if open.isEmpty, line.hasPrefix("    ") {
                var body = [String(line.dropFirst(4))]
                while i < lines.count, lines[i].hasPrefix("    ") { body.append(String(lines[i].dropFirst(4))); i += 1 }
                out.append(.code(body.joined(separator: "\n")))
                continue
            }
            open.append(line)
        }
        flush()
        return out
    }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    private static func isRule(_ t: String) -> Bool {
        let c = t.filter { $0 != " " }
        return c.count >= 3 && ["-", "*", "_"].contains { m in c.allSatisfy { String($0) == m } }
    }

    private static func isTableSeparator(_ t: String) -> Bool {
        t.contains("|") && t.contains("-") && t.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ t: String) -> [String] {
        var s = Substring(t)
        if s.hasPrefix("|") { s = s.dropFirst() }
        if s.hasSuffix("|") { s = s.dropLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false).map { trim(String($0)) }
    }

    /// Segno da mostrare e testo di una voce: "- uno", "2. due", "- [x] fatto".
    private static func listItem(_ t: String) -> (String, String)? {
        if let f = t.first, "-*+".contains(f), t.dropFirst().first == " " {
            let text = trim(String(t.dropFirst(2)))
            if text.hasPrefix("[ ] ") { return ("☐", String(text.dropFirst(4))) }
            if text.lowercased().hasPrefix("[x] ") { return ("☑", String(text.dropFirst(4))) }
            return ("•", text)
        }
        let digits = t.prefix { $0.isASCII && $0.isNumber }
        let rest = t.dropFirst(digits.count)
        if (1...9).contains(digits.count), let p = rest.first, p == "." || p == ")", rest.dropFirst().first == " " {
            return (String(digits) + ".", trim(String(rest.dropFirst(2))))
        }
        return nil
    }
}
