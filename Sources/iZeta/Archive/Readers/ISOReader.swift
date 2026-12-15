import Foundation

/// Immagini ISO 9660 con estensione Joliet (nomi Unicode lunghi) e Rock Ridge (nomi POSIX).
final class ISOReader: ArchiveReader {
    let format: ArchiveFormat = .iso
    private(set) var entries: [ArchiveEntry] = []
    private var extents: [Int: (lba: UInt64, size: UInt64)] = [:]
    private let file: RandomAccessFile
    private var blockSize: UInt64 = 2048
    private var joliet = false
    private(set) var volumeName: String?
    var comment: String? { volumeName.map { "Volume: \($0)" } }

    init(url: URL) throws {
        file = try RandomAccessFile(url: url)
        var root: Data?
        var jolietRoot: Data?
        var sector: UInt64 = 16
        while sector < 64 {
            let vd = try file.read(at: sector * 2048, count: 2048)
            let type = vd[0]
            guard vd[1..<6] == Data("CD001".utf8) else { break }
            if type == 1 {
                blockSize = UInt64(UInt16(vd[128]) | UInt16(vd[129]) << 8)
                if blockSize == 0 { blockSize = 2048 }
                root = vd.subdata(in: 156..<190)
                volumeName = String(decoding: vd[40..<72], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            } else if type == 2 {
                let esc = [UInt8](vd[88..<91])
                if esc == [0x25, 0x2F, 0x40] || esc == [0x25, 0x2F, 0x43] || esc == [0x25, 0x2F, 0x45] {
                    jolietRoot = vd.subdata(in: 156..<190)
                }
            } else if type == 255 { break }
            sector += 1
        }
        guard let r = jolietRoot ?? root else { throw ArchiveError.corrupted("descrittore di volume ISO non trovato") }
        joliet = jolietRoot != nil
        let (lba, size) = Self.extent(r)
        var visited = Set<UInt64>()
        try walk(lba: lba, size: size, prefix: "", depth: 0, visited: &visited)
    }

    private static func extent(_ rec: Data) -> (UInt64, UInt64) {
        let b = [UInt8](rec)
        let lba = UInt64(b[2]) | UInt64(b[3]) << 8 | UInt64(b[4]) << 16 | UInt64(b[5]) << 24
        let size = UInt64(b[10]) | UInt64(b[11]) << 8 | UInt64(b[12]) << 16 | UInt64(b[13]) << 24
        return (lba, size)
    }

    private func walk(lba: UInt64, size: UInt64, prefix: String, depth: Int, visited: inout Set<UInt64>) throws {
        guard depth < 64, !visited.contains(lba), size < 64 << 20 else { return }
        visited.insert(lba)
        let dir = [UInt8](try file.read(at: lba * blockSize, count: Int(size)))
        var i = 0
        while i < dir.count {
            let len = Int(dir[i])
            if len == 0 {
                // i record non attraversano i settori: si passa al successivo
                i = (i / Int(blockSize) + 1) * Int(blockSize)
                continue
            }
            guard i + len <= dir.count, len >= 34 else { break }
            let rec = Array(dir[i..<(i + len)])
            i += len
            let nameLen = Int(rec[32])
            guard 33 + nameLen <= rec.count else { continue }
            let rawName = Array(rec[33..<(33 + nameLen)])
            if nameLen == 1 && (rawName[0] == 0 || rawName[0] == 1) { continue }
            let flags = rec[25]
            let isDir = flags & 0x02 != 0
            var name: String
            if joliet {
                name = String(data: Data(rawName), encoding: .utf16BigEndian) ?? String(decoding: rawName, as: UTF8.self)
            } else {
                name = String(decoding: rawName, as: UTF8.self)
                // Rock Ridge: voce NM nell'area di sistema
                var su = 33 + nameLen + (nameLen % 2 == 0 ? 1 : 0)
                var rrName = ""
                while su + 4 <= rec.count {
                    let sig = String(decoding: rec[su..<(su + 2)], as: UTF8.self)
                    let l = Int(rec[su + 2])
                    guard l >= 4, su + l <= rec.count else { break }
                    if sig == "NM", l > 5 { rrName += String(decoding: rec[(su + 5)..<(su + l)], as: UTF8.self) }
                    su += l
                }
                if !rrName.isEmpty { name = rrName }
            }
            if let semi = name.lastIndex(of: ";") { name = String(name[..<semi]) }
            if name.hasSuffix(".") && !isDir { name.removeLast() }
            let (elba, esize) = Self.extent(Data(rec))
            let path = prefix.isEmpty ? name : prefix + "/" + name
            let id = entries.count
            var e = ArchiveEntry(id: id, path: ArchiveEntry.normalize(path), isDirectory: isDir, size: isDir ? 0 : Int64(esize))
            e.modified = Self.date(Array(rec[18..<25]))
            entries.append(e)
            if isDir {
                try walk(lba: elba, size: esize, prefix: path, depth: depth + 1, visited: &visited)
            } else {
                extents[id] = (elba, esize)
            }
        }
    }

    private static func date(_ b: [UInt8]) -> Date? {
        var c = DateComponents()
        c.year = 1900 + Int(b[0]); c.month = Int(b[1]); c.day = Int(b[2])
        c.hour = Int(b[3]); c.minute = Int(b[4]); c.second = Int(b[5])
        c.timeZone = TimeZone(secondsFromGMT: Int(Int8(bitPattern: b[6])) * 15 * 60)
        return Calendar(identifier: .gregorian).date(from: c)
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard let ext = extents[entry.id] else { return }
        var remaining = ext.size
        try file.handle.seek(toOffset: ext.lba * blockSize)
        while remaining > 0 {
            try progress.check()
            let n = Int(min(remaining, 1 << 20))
            guard let d = try file.handle.read(upToCount: n), d.count == n else { throw ArchiveError.corrupted("ISO troncata") }
            remaining -= UInt64(n)
            try sink(d)
        }
    }
}
