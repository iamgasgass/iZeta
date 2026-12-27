import Foundation

/// Rientra un JSON senza cambiare l'ordine delle chiavi né il modo in cui sono scritti numeri e stringhe.
enum JSONFormatter {
    static func pretty(_ text: String, indent: String = "  ") -> String? {
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) != nil else { return nil }
        var out: [UInt8] = []
        let step = Array(indent.utf8)
        var depth = 0
        var inString = false, escaped = false
        let src = Array(text.utf8)
        func newline() {
            out.append(0x0A)
            for _ in 0..<depth { out += step }
        }
        var i = 0
        while i < src.count {
            let c = src[i]
            defer { i += 1 }
            if inString {
                out.append(c)
                if escaped { escaped = false } else if c == 0x5C { escaped = true } else if c == 0x22 { inString = false }
                continue
            }
            switch c {
            case 0x20, 0x09, 0x0A, 0x0D: continue
            case 0x22: inString = true; out.append(c)
            case 0x7B, 0x5B:
                out.append(c)
                // un contenitore vuoto resta sulla stessa riga
                var j = i + 1
                while j < src.count, [0x20, 0x09, 0x0A, 0x0D].contains(src[j]) { j += 1 }
                if j < src.count, src[j] == c + 2 { out.append(src[j]); i = j } else { depth += 1; newline() }
            case 0x7D, 0x5D: depth -= 1; newline(); out.append(c)
            case 0x2C: out.append(c); newline()
            case 0x3A: out += [0x3A, 0x20]
            default: out.append(c)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
