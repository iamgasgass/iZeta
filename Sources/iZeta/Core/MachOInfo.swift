import Foundation

/// Informazioni su un eseguibile o una libreria Mach-O: architetture, librerie collegate, firma, diritti.
struct MachOInfo {
    struct Slice: Identifiable {
        let id: Int
        var architecture = ""
        var type = ""
        var size: UInt64 = 0
        var platform = ""
        var minimumOS = ""
        var sdk = ""
        var uuid = ""
        var libraries: [String] = []
        var rpaths: [String] = []
        var segments: [(name: String, size: UInt64)] = []
        var isEncrypted = false
        var isPIE = false
        var hasSwift = false
        var installName = ""
        var signingIdentifier = ""
        var teamIdentifier = ""
        var entitlements = ""
    }

    var slices: [Slice] = []
    var isFat = false

    static func isMachO(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let b = [UInt8]((try? h.read(upToCount: 8)) ?? Data())
        guard b.count == 8 else { return false }
        if [[0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCF], [0xFE, 0xED, 0xFA, 0xCE]].contains(Array(b[0..<4])) { return true }
        // "CAFEBABE" è anche la firma delle classi Java: lì il secondo campo è la versione (≥ 45)
        return (b[0..<4] == [0xCA, 0xFE, 0xBA, 0xBE] || b[0..<4] == [0xCA, 0xFE, 0xBA, 0xBF]) && b[4] == 0 && b[5] == 0 && b[6] == 0 && b[7] < 40
    }

    init(url: URL) throws {
        let file = try RandomAccessFile(url: url)
        let magic = [UInt8](try file.read(at: 0, count: 4))
        if magic == [0xCA, 0xFE, 0xBA, 0xBE] || magic == [0xCA, 0xFE, 0xBA, 0xBF] {
            isFat = true
            let wide = magic[3] == 0xBF
            let count = Int(Self.number(try file.read(at: 4, count: 4), 0, 4, big: true))
            guard count > 0, count < 64 else { throw ArchiveError.corrupted("intestazione universale non valida") }
            for i in 0..<count {
                let step = wide ? 32 : 20
                let a = try file.read(at: UInt64(8 + i * step), count: step)
                let offset = wide ? Self.number(a, 8, 8, big: true) : Self.number(a, 8, 4, big: true)
                let size = wide ? Self.number(a, 16, 8, big: true) : Self.number(a, 12, 4, big: true)
                slices.append(try Self.slice(file, id: i, at: offset, size: size))
            }
        } else {
            slices = [try Self.slice(file, id: 0, at: 0, size: file.size)]
        }
    }

    private static func number(_ d: Data, _ at: Int, _ width: Int, big: Bool) -> UInt64 {
        guard at >= 0, at + width <= d.count else { return 0 }
        let part = d[(d.startIndex + at)..<(d.startIndex + at + width)]
        return big ? part.reduce(0) { $0 << 8 | UInt64($1) } : part.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func cString(_ d: Data, _ at: Int, max: Int = .max) -> String {
        guard at >= 0, at < d.count else { return "" }
        let tail = d[(d.startIndex + at)...].prefix(max)
        return String(decoding: tail.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func version(_ v: UInt64) -> String {
        let patch = v & 0xFF
        return "\(v >> 16).\((v >> 8) & 0xFF)" + (patch == 0 ? "" : ".\(patch)")
    }

    private static func slice(_ file: RandomAccessFile, id: Int, at base: UInt64, size: UInt64) throws -> Slice {
        let head = try file.read(at: base, count: 28)
        let magic = [UInt8](head[head.startIndex..<(head.startIndex + 4)])
        let big = magic[0] == 0xFE
        let wide = magic == [0xCF, 0xFA, 0xED, 0xFE] || magic == [0xFE, 0xED, 0xFA, 0xCF]
        guard wide || magic == [0xCE, 0xFA, 0xED, 0xFE] || magic == [0xFE, 0xED, 0xFA, 0xCE] else {
            throw ArchiveError.corrupted("firma Mach-O mancante")
        }
        var s = Slice(id: id)
        s.size = size
        s.architecture = architecture(cpu: number(head, 4, 4, big: big), sub: number(head, 8, 4, big: big))
        let types: [UInt64: String] = [1: "Oggetto", 2: "Eseguibile", 4: "Core dump", 6: "Libreria dinamica", 7: "Caricatore dinamico",
                                       8: "Bundle", 9: "Libreria (solo simboli)", 10: "Simboli di debug", 11: "Estensione del kernel", 12: "Fileset"]
        let type = number(head, 12, 4, big: big)
        s.type = types[type] ?? "Tipo \(type)"
        s.isPIE = number(head, 24, 4, big: big) & 0x200000 != 0
        let commands = Int(number(head, 16, 4, big: big))
        let length = Int(number(head, 20, 4, big: big))
        guard commands < 100_000, length < 64 << 20 else { throw ArchiveError.corrupted("comandi di caricamento non validi") }
        let d = try file.read(at: base + (wide ? 32 : 28), count: length)
        var pos = 0
        for _ in 0..<commands where pos + 8 <= d.count {
            let cmd = number(d, pos, 4, big: big) & 0x7FFF_FFFF
            let n = Int(number(d, pos + 4, 4, big: big))
            guard n >= 8, pos + n <= d.count else { break }
            let start = d.startIndex + pos
            let c = Data(d[start..<(start + n)])
            pos += n
            func u32(_ at: Int) -> UInt64 { number(c, at, 4, big: big) }
            switch cmd {
            case 0x1: s.segments.append((cString(c, 8, max: 16), u32(28)))
            case 0x19: s.segments.append((cString(c, 8, max: 16), number(c, 32, 8, big: big)))
            case 0xC, 0x18, 0x1F, 0x23:
                let name = cString(c, Int(u32(8)))
                s.libraries.append(name + (cmd == 0x18 ? " (facoltativa)" : ""))
                if name.contains("libswift") { s.hasSwift = true }
            case 0xD: s.installName = cString(c, Int(u32(8)))
            case 0x1C: s.rpaths.append(cString(c, Int(u32(8))))
            case 0x1B:
                let b = [UInt8](c).dropFirst(8).prefix(16)
                if b.count == 16 {
                    let hex = b.map { String(format: "%02X", $0) }
                    s.uuid = [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]].map { $0.joined() }.joined(separator: "-")
                }
            case 0x21, 0x2C: if u32(16) != 0 { s.isEncrypted = true }
            case 0x24, 0x25, 0x2F, 0x30:
                s.platform = [0x24: "macOS", 0x25: "iOS", 0x2F: "tvOS", 0x30: "watchOS"][cmd] ?? ""
                s.minimumOS = version(u32(8))
                s.sdk = version(u32(12))
            case 0x32:
                let names: [UInt64: String] = [1: "macOS", 2: "iOS", 3: "tvOS", 4: "watchOS", 5: "bridgeOS", 6: "Mac Catalyst", 7: "iOS (simulatore)",
                                               8: "tvOS (simulatore)", 9: "watchOS (simulatore)", 10: "DriverKit", 11: "visionOS", 12: "visionOS (simulatore)"]
                s.platform = names[u32(8)] ?? "Piattaforma \(u32(8))"
                s.minimumOS = version(u32(12))
                s.sdk = version(u32(16))
            case 0x1D:
                let offset = u32(8), count = u32(12)
                if count > 0, count < 32 << 20, let blob = try? file.read(at: base + offset, count: Int(count)) { signature(blob, into: &s) }
            default: break
            }
        }
        return s
    }

    /// Firma del codice: identificativo, team ed entitlements (sempre big-endian).
    private static func signature(_ d: Data, into s: inout Slice) {
        guard number(d, 0, 4, big: true) == 0xFADE_0CC0 else { return }
        let count = Int(min(number(d, 8, 4, big: true), 64))
        for i in 0..<count {
            let at = Int(number(d, 12 + i * 8 + 4, 4, big: true))
            let magic = number(d, at, 4, big: true)
            let length = Int(number(d, at + 4, 4, big: true))
            guard length >= 8, at + length <= d.count else { continue }
            let blob = Data(d[(d.startIndex + at)..<(d.startIndex + at + length)])
            if magic == 0xFADE_7171 {
                s.entitlements = String(decoding: blob.dropFirst(8), as: UTF8.self)
            } else if magic == 0xFADE_0C02, s.signingIdentifier.isEmpty {
                s.signingIdentifier = cString(blob, Int(number(blob, 20, 4, big: true)))
                if number(blob, 8, 4, big: true) >= 0x20200 {
                    let team = Int(number(blob, 48, 4, big: true))
                    if team > 0 { s.teamIdentifier = cString(blob, team) }
                }
            }
        }
    }

    private static func architecture(cpu: UInt64, sub: UInt64) -> String {
        switch cpu {
        case 0x0100_000C: return sub & 0xFF == 2 ? "arm64e" : "arm64"
        case 0x0200_000C: return "arm64_32"
        case 12:
            switch sub & 0xFF {
            case 9: return "armv7"
            case 11: return "armv7s"
            case 12: return "armv7k"
            case 6: return "armv6"
            default: return "arm"
            }
        case 0x0100_0007: return sub & 0xFF == 8 ? "x86_64h" : "x86_64"
        case 7: return "i386"
        case 18: return "ppc"
        case 0x0100_0012: return "ppc64"
        default: return "CPU \(cpu)"
        }
    }
}
