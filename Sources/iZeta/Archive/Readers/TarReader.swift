import Foundation

/// TAR in streaming da file: ustar, GNU (nomi lunghi L/K, numeri base-256) e PAX (x/g).
final class TarReader: ArchiveReader {
    let format: ArchiveFormat = .tar
    private(set) var entries: [ArchiveEntry] = []
    private var offsets: [Int: UInt64] = [:]
    private let file: RandomAccessFile

    static func isValidHeader(_ block: Data) -> Bool {
        guard block.count >= 512 else { return false }
        let b = [UInt8](block)
        if b.allSatisfy({ $0 == 0 }) { return false }
        guard let stored = parseNumber(Array(b[148..<156])) else { return false }
        var sum = 0
        for i in 0..<512 { sum += (148..<156).contains(i) ? 32 : Int(b[i]) }
        return Int64(sum) == stored
    }

    static func parseNumber(_ field: [UInt8]) -> Int64? {
        guard let first = field.first else { return nil }
        if first & 0x80 != 0 {
            // GNU base-256
            var v: Int64 = Int64(first & 0x7F)
            for c in field.dropFirst() { v = (v << 8) | Int64(c) }
            return v
        }
        let s = String(decoding: field.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return 0 }
        return Int64(s, radix: 8)
    }

    private static func string(_ b: [UInt8], _ r: Range<Int>) -> String {
        let slice = b[r].prefix { $0 != 0 }
        return String(data: Data(slice), encoding: .utf8) ?? String(decoding: slice, as: UTF8.self)
    }

    init(url: URL) throws {
        file = try RandomAccessFile(url: url)
        var pos: UInt64 = 0
        var longName: String?
        var longLink: String?
        var pax: [String: String] = [:]
        var globalPax: [String: String] = [:]
        var index = 0
        var seen: [String: Int] = [:]
        while pos + 512 <= file.size {
            let block = try file.read(at: pos, count: 512)
            let b = [UInt8](block)
            if b.allSatisfy({ $0 == 0 }) { break }
            guard Self.isValidHeader(block) else {
                if entries.isEmpty { throw ArchiveError.corrupted("intestazione TAR non valida") }
                break
            }
            let size = UInt64(max(0, Self.parseNumber(Array(b[124..<136])) ?? 0))
            let type = b[156]
            let dataPos = pos + 512
            let next = dataPos + ((size + 511) / 512) * 512
            defer { pos = next }
            func payload() throws -> String {
                let d = try file.read(at: dataPos, count: Int(min(size, 1 << 20)))
                return String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
            }
            switch type {
            case UInt8(ascii: "L"): longName = try payload(); continue
            case UInt8(ascii: "K"): longLink = try payload(); continue
            case UInt8(ascii: "x"), UInt8(ascii: "g"):
                let rec = Self.parsePax(try file.read(at: dataPos, count: Int(min(size, 4 << 20))))
                if type == UInt8(ascii: "g") { globalPax.merge(rec) { $1 } } else { pax = rec }
                continue
            default: break
            }
            var name = Self.string(b, 0..<100)
            let magic = Self.string(b, 257..<263)
            if magic.hasPrefix("ustar") {
                let prefix = Self.string(b, 345..<500)
                if !prefix.isEmpty { name = prefix + "/" + name }
            }
            let meta = globalPax.merging(pax) { $1 }
            if let p = meta["path"] { name = p } else if let l = longName { name = l }
            var link = Self.string(b, 157..<257)
            if let l = meta["linkpath"] { link = l } else if let l = longLink { link = l }
            var realSize = Int64(size)
            if let s = meta["size"], let v = Int64(s) { realSize = v }
            var mtime = Date(timeIntervalSince1970: TimeInterval(Self.parseNumber(Array(b[136..<148])) ?? 0))
            if let m = meta["mtime"], let v = Double(m) { mtime = Date(timeIntervalSince1970: v) }
            let mode = UInt16(truncatingIfNeeded: Self.parseNumber(Array(b[100..<108])) ?? 0o644)
            longName = nil; longLink = nil; pax = [:]

            let isDir = type == UInt8(ascii: "5") || name.hasSuffix("/")
            let isSym = type == UInt8(ascii: "2")
            let isHard = type == UInt8(ascii: "1")
            guard type == 0 || type == UInt8(ascii: "0") || type == UInt8(ascii: "7") || isDir || isSym || isHard else { continue }
            let path = ArchiveEntry.normalize(name)
            guard !path.isEmpty else { continue }
            var e = ArchiveEntry(id: index, path: path, isDirectory: isDir, size: isDir || isSym ? 0 : realSize)
            e.modified = mtime
            e.permissions = mode & 0o7777
            e.isSymlink = isSym
            e.linkTarget = isSym || isHard ? link : nil
            e.method = isHard ? "Collegamento" : nil
            if isHard, let target = seen[ArchiveEntry.normalize(link)], let off = offsets[target] {
                e.size = entries.first { $0.id == target }?.size ?? 0
                offsets[index] = off
            } else {
                offsets[index] = dataPos
            }
            if let old = seen[path], let i = entries.firstIndex(where: { $0.id == old }) { entries.remove(at: i) }
            seen[path] = index
            entries.append(e)
            index += 1
        }
    }

    private static func parsePax(_ d: Data) -> [String: String] {
        var out: [String: String] = [:]
        var b = [UInt8](d)[...]
        while let sp = b.firstIndex(of: 0x20) {
            guard let len = Int(String(decoding: b[b.startIndex..<sp], as: UTF8.self)), len > 0,
                  b.startIndex + len <= b.endIndex else { break }
            let rec = b[(sp + 1)..<(b.startIndex + len - 1)]
            if let eq = rec.firstIndex(of: UInt8(ascii: "=")) {
                out[String(decoding: rec[rec.startIndex..<eq], as: UTF8.self)] = String(decoding: rec[(eq + 1)...], as: UTF8.self)
            }
            b = b[(b.startIndex + len)...]
        }
        return out
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard !entry.isDirectory, !entry.isSymlink, let off = offsets[entry.id] else { return }
        var remaining = UInt64(entry.size)
        try file.handle.seek(toOffset: off)
        while remaining > 0 {
            try progress.check()
            let n = Int(min(remaining, 1 << 20))
            guard let d = try file.handle.read(upToCount: n), d.count == n else { throw ArchiveError.corrupted("TAR troncato") }
            remaining -= UInt64(n)
            try sink(d)
        }
    }
}
