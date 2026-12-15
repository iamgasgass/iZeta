import Foundation

/// Lettura little-endian da un blocco di byte.
struct ByteReader {
    let data: Data
    var pos: Int

    init(_ data: Data, at pos: Int = 0) {
        self.data = data
        self.pos = pos
    }

    var remaining: Int { data.count - pos }

    mutating func u8() throws -> UInt8 {
        guard pos + 1 <= data.count else { throw ArchiveError.corrupted("intestazione troncata") }
        defer { pos += 1 }
        return data[data.startIndex + pos]
    }

    mutating func u16() throws -> UInt16 {
        let a = UInt16(try u8()), b = UInt16(try u8())
        return a | (b << 8)
    }

    mutating func u32() throws -> UInt32 {
        let a = UInt32(try u16()), b = UInt32(try u16())
        return a | (b << 16)
    }

    mutating func u64() throws -> UInt64 {
        let a = UInt64(try u32()), b = UInt64(try u32())
        return a | (b << 32)
    }

    mutating func bytes(_ n: Int) throws -> Data {
        guard n >= 0, pos + n <= data.count else { throw ArchiveError.corrupted("intestazione troncata") }
        defer { pos += n }
        let s = data.startIndex + pos
        return data.subdata(in: s..<(s + n))
    }

    mutating func skip(_ n: Int) throws {
        guard pos + n <= data.count else { throw ArchiveError.corrupted("intestazione troncata") }
        pos += n
    }
}

/// Scrittura little-endian in un buffer.
struct ByteWriter {
    var data = Data()

    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { data.append(UInt8(v & 0xFF)); data.append(UInt8(v >> 8)) }
    mutating func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
    mutating func u64(_ v: UInt64) { u32(UInt32(v & 0xFFFF_FFFF)); u32(UInt32(v >> 32)) }
    mutating func bytes(_ d: Data) { data.append(d) }
    mutating func bytes(_ d: [UInt8]) { data.append(contentsOf: d) }
}

/// Lettura casuale da file.
final class RandomAccessFile {
    let handle: FileHandle
    let size: UInt64

    init(url: URL) throws {
        do {
            handle = try FileHandle(forReadingFrom: url)
            size = try handle.seekToEnd()
        } catch {
            throw ArchiveError.io("impossibile aprire il file: \(error.localizedDescription)")
        }
    }

    deinit { try? handle.close() }

    func read(at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        let d = try handle.read(upToCount: count) ?? Data()
        guard d.count == count else { throw ArchiveError.corrupted("fine del file inattesa") }
        return d
    }
}

enum DOSDate {
    static func decode(date: UInt16, time: UInt16) -> Date? {
        var c = DateComponents()
        c.year = Int(date >> 9) + 1980
        c.month = Int((date >> 5) & 0xF)
        c.day = Int(date & 0x1F)
        c.hour = Int(time >> 11)
        c.minute = Int((time >> 5) & 0x3F)
        c.second = Int(time & 0x1F) * 2
        guard (1...12).contains(c.month!), (1...31).contains(c.day!) else { return nil }
        return Calendar.current.date(from: c)
    }

    static func encode(_ d: Date) -> (date: UInt16, time: UInt16) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        let year = max(1980, min(2107, c.year ?? 1980))
        let date = UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        return (date, time)
    }
}

/// Percorso canonico confrontabile. Su iOS la stessa cartella può arrivare come "/private/var/…"
/// o "/var/…" a seconda dell'API che ha prodotto l'URL (gli enumeratori di FileManager, per
/// esempio, usano la prima forma). Si risolve la parte esistente del percorso, anche se il file
/// finale non esiste ancora, e si riattacca il resto.
enum CanonicalPath {
    static func of(_ url: URL) -> String {
        let fm = FileManager.default
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !fm.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            tail.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var p = existing.resolvingSymlinksInPath().path
        if p.hasPrefix("/private/var/") { p = String(p.dropFirst("/private".count)) }
        for c in tail { p = (p as NSString).appendingPathComponent(c) }
        return p
    }

    /// Percorso di `url` relativo a `base` ("" se coincidono, nil se è fuori).
    static func relative(_ url: URL, to base: URL) -> String? {
        let p = of(url), b = of(base)
        if p == b { return "" }
        return p.hasPrefix(b + "/") ? String(p.dropFirst(b.count + 1)) : nil
    }
}
