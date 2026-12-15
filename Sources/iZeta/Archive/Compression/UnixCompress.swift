import Foundation

/// Decodificatore LZW per i file ".Z" (compress di Unix), con la stessa gestione
/// dei gruppi di codici (allineamento a 8×bit) dell'implementazione storica.
enum UnixCompress {
    static func decompress(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count >= 3, b[0] == 0x1F, b[1] == 0x9D else { throw ArchiveError.corrupted("intestazione .Z non valida") }
        let maxBits = Int(b[2] & 0x1F)
        let blockMode = b[2] & 0x80 != 0
        guard (9...16).contains(maxBits) else { throw ArchiveError.unsupported(".Z con \(maxBits) bit") }
        let tableSize = 1 << maxBits
        var prefix = [UInt16](repeating: 0, count: tableSize)
        var suffix = [UInt8](repeating: 0, count: tableSize)
        for i in 0..<256 { suffix[i] = UInt8(i) }
        var stack = [UInt8]()
        stack.reserveCapacity(tableSize)
        var out = [UInt8]()
        out.reserveCapacity(b.count * 3)

        let totalBits = (b.count - 3) * 8
        var bitPos = 0          // relativo all'inizio dei codici
        var mark = 0            // inizio del gruppo corrente (in bit)
        var bits = 9
        var mask = (1 << bits) - 1
        var end = blockMode ? 256 : 255
        var prev = -1
        var finalChar: UInt8 = 0

        func flushToBoundary() {
            let usedBytes = (bitPos - mark + 7) / 8
            let rem = usedBytes % bits
            let skip = rem == 0 ? 0 : bits - rem
            bitPos = mark + (usedBytes + skip) * 8
            mark = bitPos
        }

        func readCode() -> Int? {
            guard bitPos + bits <= totalBits else { return nil }
            var v = 0
            var got = 0
            var p = bitPos
            while got < bits {
                let byte = Int(b[3 + p / 8])
                let off = p % 8
                let take = min(8 - off, bits - got)
                v |= ((byte >> off) & ((1 << take) - 1)) << got
                got += take
                p += take
            }
            bitPos += bits
            return v
        }

        while true {
            if end >= mask && bits < maxBits {
                flushToBoundary()
                bits += 1
                mask = (1 << bits) - 1
            }
            guard var code = readCode() else { break }
            if prev == -1 {
                guard code < 256 else { throw ArchiveError.corrupted("primo codice .Z non valido") }
                prev = code
                finalChar = UInt8(code)
                out.append(finalChar)
                continue
            }
            if code == 256 && blockMode {
                flushToBoundary()
                bits = 9
                mask = (1 << bits) - 1
                end = 255
                continue
            }
            let incoming = code
            stack.removeAll(keepingCapacity: true)
            if code > end {
                guard code == end + 1 else { throw ArchiveError.corrupted("codice .Z non valido") }
                stack.append(finalChar)
                code = prev
            }
            while code >= 256 {
                stack.append(suffix[code])
                code = Int(prefix[code])
            }
            finalChar = UInt8(code)
            stack.append(finalChar)
            out.append(contentsOf: stack.reversed())
            if end < tableSize - 1 {
                end += 1
                prefix[end] = UInt16(prev)
                suffix[end] = finalChar
            }
            prev = incoming
        }
        return Data(out)
    }
}
