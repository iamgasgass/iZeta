import Foundation

/// Scrive archivi TAR in formato ustar, con record PAX per nomi lunghi, file oltre 8 GB e date precise.
/// Lo stile `.debian` è quello accettato da dpkg: nomi lunghi alla maniera GNU, niente PAX, proprietario root.
final class TarWriter {
    enum Style { case pax, debian }

    private let handle: FileHandle
    private let style: Style

    init(url: URL, style: Style = .pax) throws {
        self.style = style
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let h = try? FileHandle(forWritingTo: url) else { throw ArchiveError.io("impossibile creare \(url.lastPathComponent)") }
        handle = h
    }

    deinit { try? handle.close() }

    private func octal(_ v: Int64, _ width: Int) -> [UInt8] {
        let s = String(v, radix: 8)
        let padded = String(repeating: "0", count: max(0, width - 1 - s.count)) + s
        return Array(padded.utf8.suffix(width - 1)) + [0]
    }

    private func header(name: String, size: Int64, mode: UInt16, mtime: Date, type: UInt8, link: String = "") -> Data {
        header(nameBytes: Array(name.utf8), size: size, mode: mode, mtime: mtime, type: type, linkBytes: Array(link.utf8))
    }

    private func header(nameBytes: [UInt8], size: Int64, mode: UInt16, mtime: Date, type: UInt8, linkBytes: [UInt8]) -> Data {
        var b = [UInt8](repeating: 0, count: 512)
        func put(_ bytes: [UInt8], at off: Int, max: Int) {
            for (i, c) in bytes.prefix(max).enumerated() { b[off + i] = c }
        }
        put(nameBytes, at: 0, max: 100)
        put(octal(Int64(mode), 8), at: 100, max: 8)
        put(octal(0, 8), at: 108, max: 8)
        put(octal(0, 8), at: 116, max: 8)
        put(octal(min(size, 0o77777777777), 12), at: 124, max: 12)
        put(octal(min(max(0, Int64(mtime.timeIntervalSince1970)), 0o77777777777), 12), at: 136, max: 12)
        put(Array("        ".utf8), at: 148, max: 8)
        b[156] = type
        put(linkBytes, at: 157, max: 100)
        let owner = style == .debian ? "root" : "mobile"
        // GNU: "ustar  \0"; POSIX: "ustar\0" + "00"
        put(style == .debian ? Array("ustar  ".utf8) + [0] : Array("ustar".utf8) + [0] + Array("00".utf8), at: 257, max: 8)
        put(Array(owner.utf8), at: 265, max: 32)
        put(Array(owner.utf8), at: 297, max: 32)
        let sum = b.reduce(0) { $0 + Int($1) }
        put(Array(String(format: "%06o", sum).utf8) + [0, 0x20], at: 148, max: 8)
        return Data(b)
    }

    private func paxRecord(_ key: String, _ value: String) -> Data {
        let body = " \(key)=\(value)\n"
        var len = body.utf8.count + 1
        while String(len).count + body.utf8.count != len { len = String(len).count + body.utf8.count }
        return Data("\(len)\(body)".utf8)
    }

    private func pad(_ size: Int64) throws {
        let r = Int(size % 512)
        if r != 0 { try handle.write(contentsOf: Data(count: 512 - r)) }
    }

    /// Nome lungo in stile GNU: una voce fittizia il cui contenuto è il nome completo.
    private func writeLongRecord(_ value: String, type: UInt8) throws {
        let d = Data(value.utf8) + [0]
        try handle.write(contentsOf: header(name: "././@LongLink", size: Int64(d.count), mode: 0o644,
                                            mtime: Date(timeIntervalSince1970: 0), type: type))
        try handle.write(contentsOf: d)
        try pad(Int64(d.count))
    }

    private func writeEntryHeader(name: String, size: Int64, mode: UInt16, mtime: Date, type: UInt8, link: String = "") throws {
        if style == .debian {
            guard size <= 0o77777777777 else { throw ArchiveError.unsupported("file oltre 8 GB in un pacchetto DEB") }
            if link.utf8.count > 99 { try writeLongRecord(link, type: UInt8(ascii: "K")) }
            if name.utf8.count > 99 { try writeLongRecord(name, type: UInt8(ascii: "L")) }
            // byte esatti: un nome tagliato a metà di un carattere UTF-8 non va ricodificato
            let head = header(nameBytes: Array(name.utf8.prefix(99)), size: size, mode: mode, mtime: mtime, type: type,
                          linkBytes: Array(link.utf8.prefix(99)))
            try handle.write(contentsOf: head)
            return
        }
        var pax = Data()
        if name.utf8.count > 99 || !name.allSatisfy(\.isASCII) { pax.append(paxRecord("path", name)) }
        if link.utf8.count > 99 { pax.append(paxRecord("linkpath", link)) }
        if size > 0o77777777777 { pax.append(paxRecord("size", String(size))) }
        pax.append(paxRecord("mtime", String(format: "%.6f", mtime.timeIntervalSince1970)))
        if !pax.isEmpty {
            let paxName = String(decoding: ("PaxHeader/" + name).utf8.prefix(99), as: UTF8.self)
            try handle.write(contentsOf: header(name: paxName, size: Int64(pax.count), mode: 0o644, mtime: mtime,
                                                type: UInt8(ascii: "x")))
            try handle.write(contentsOf: pax)
            try pad(Int64(pax.count))
        }
        let shortName = String(decoding: name.utf8.prefix(99), as: UTF8.self)
        try handle.write(contentsOf: header(name: shortName, size: size, mode: mode, mtime: mtime, type: type,
                                            link: String(decoding: link.utf8.prefix(99), as: UTF8.self)))
    }

    func addDirectory(name: String, modified: Date, mode: UInt16 = 0o755) throws {
        try writeEntryHeader(name: name.hasSuffix("/") ? name : name + "/", size: 0, mode: mode, mtime: modified, type: UInt8(ascii: "5"))
    }

    func addSymlink(name: String, target: String, modified: Date) throws {
        try writeEntryHeader(name: name, size: 0, mode: 0o777, mtime: modified, type: UInt8(ascii: "2"), link: target)
    }

    func addFile(at url: URL, name: String, mode forced: UInt16? = nil, progress: ArchiveProgress, onBytes: (Int) -> Void) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = attrs[.modificationDate] as? Date ?? Date()
        let mode = forced ?? UInt16(truncatingIfNeeded: (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644)
        try writeEntryHeader(name: name, size: size, mode: mode, mtime: mtime, type: UInt8(ascii: "0"))
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var written: Int64 = 0
        while written < size, let d = try input.read(upToCount: 1 << 20), !d.isEmpty {
            try progress.check()
            let part = d.prefix(Int(size - written))
            try handle.write(contentsOf: part)
            written += Int64(part.count)
            onBytes(part.count)
        }
        if written < size { try handle.write(contentsOf: Data(count: Int(size - written))) }
        try pad(size)
    }

    func finish() throws {
        try handle.write(contentsOf: Data(count: 1024))
        try handle.synchronize()
        try handle.close()
    }
}
