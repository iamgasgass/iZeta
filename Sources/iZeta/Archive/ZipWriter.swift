import Foundation
import Security

/// Crea archivi ZIP in streaming: Deflate o Store, Zip64 automatico, nomi UTF-8,
/// cifratura AES-256 (WinZip AE-2) o ZipCrypto, date estese e permessi Unix.
final class ZipWriter {
    enum Method { case store, deflate }
    enum Encryption: String, CaseIterable, Identifiable {
        case aes256, zipCrypto
        var id: String { rawValue }
        var label: String { self == .aes256 ? "AES-256" : "ZipCrypto (compatibile)" }
    }

    private struct Central {
        var name: Data
        var flags: UInt16
        var method: UInt16
        var time: UInt16
        var date: UInt16
        var crc: UInt32
        var csize: UInt64
        var usize: UInt64
        var offset: UInt64
        var mode: UInt16
        var mtime: Date
        var aes: Bool
        var actualMethod: UInt16
    }

    private let handle: FileHandle
    private let method: Method
    private let level: CompressionLevel
    private let password: String?
    private let encryption: Encryption
    private var central: [Central] = []
    private var names = Set<String>()
    private let chunk = 1 << 20

    init(url: URL, method: Method = .deflate, level: CompressionLevel = .normal, password: String? = nil, encryption: Encryption = .aes256) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let h = try? FileHandle(forUpdating: url) else { throw ArchiveError.io("impossibile creare \(url.lastPathComponent)") }
        handle = h
        self.method = method
        self.level = level
        self.password = (password?.isEmpty ?? true) ? nil : password
        self.encryption = encryption
    }

    deinit { try? handle.close() }

    private func uniqueName(_ name: String) -> String {
        var n = name
        var i = 2
        while names.contains(n) {
            let ns = name as NSString
            let ext = ns.pathExtension
            let base = ext.isEmpty ? name : ns.deletingPathExtension
            n = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            i += 1
        }
        names.insert(n)
        return n
    }

    // MARK: Voci

    func addDirectory(name: String, modified: Date = Date(), mode: UInt16 = 0o755) throws {
        var n = name.hasSuffix("/") ? name : name + "/"
        n = uniqueName(n)
        let offset = try handle.offset()
        let (d, t) = DOSDate.encode(modified)
        let rec = Central(name: Data(n.utf8), flags: 0x800, method: 0, time: t, date: d, crc: 0, csize: 0, usize: 0,
                          offset: offset, mode: 0o040000 | mode, mtime: modified, aes: false, actualMethod: 0)
        try handle.write(contentsOf: localHeader(rec, zip64: false))
        central.append(rec)
    }

    /// Aggiunge un file leggendo a blocchi; `progress` riceve i byte letti.
    func addFile(at url: URL, name: String, progress: ArchiveProgress? = nil, onBytes: ((Int) -> Void)? = nil) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = attrs[.modificationDate] as? Date ?? Date()
        let perm = UInt16((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644)
        try addEntry(name: name, size: size, modified: mtime, mode: 0o100000 | perm, progress: progress, onBytes: onBytes) {
            try FileHandle(forReadingFrom: url)
        }
    }

    /// Collegamento simbolico: la destinazione è il contenuto della voce, come fa Info-ZIP.
    func addSymlink(name: String, target: String, modified: Date = Date()) throws {
        try addData(Data(target.utf8), name: name, modified: modified, mode: 0o120755)
    }

    func addData(_ data: Data, name: String, modified: Date = Date(), mode: UInt16 = 0o100644) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try addEntry(name: name, size: UInt64(data.count), modified: modified, mode: mode, progress: nil, onBytes: nil) {
            try FileHandle(forReadingFrom: tmp)
        }
    }

    private func addEntry(name: String, size: UInt64, modified: Date, mode: UInt16, progress: ArchiveProgress?,
                          onBytes: ((Int) -> Void)?, open: () throws -> FileHandle) throws {
        let n = uniqueName(name)
        let zip64 = size >= 0xFFFF_FF00
        let offset = try handle.offset()
        let (d, t) = DOSDate.encode(modified)
        let useAES = password != nil && encryption == .aes256
        let useZC = password != nil && encryption == .zipCrypto

        // ZipCrypto richiede il CRC prima dei dati (nessun data descriptor): primo passaggio
        var crc = CRC32()
        if useZC {
            let h = try open()
            defer { try? h.close() }
            while let d = try h.read(upToCount: chunk), !d.isEmpty {
                try progress?.check()
                crc.update(d)
            }
        }

        var chosen: Method = (method == .deflate && size > 0) ? .deflate : .store
        var rec = Central(name: Data(n.utf8), flags: 0x800 | (password != nil ? 1 : 0), method: 0, time: t, date: d,
                          crc: 0, csize: 0, usize: size, offset: offset, mode: mode, mtime: modified,
                          aes: useAES, actualMethod: 0)

        for attempt in 0..<2 {
            try handle.truncate(atOffset: offset)
            try handle.seek(toOffset: offset)
            rec.actualMethod = chosen == .deflate ? 8 : 0
            rec.method = useAES ? 99 : rec.actualMethod
            let header = localHeader(rec, zip64: zip64)
            try handle.write(contentsOf: header)
            let dataStart = offset + UInt64(header.count)

            var aes: WinZipAES?
            var zc: ZipCryptoCipher?
            if useAES {
                let salt = WinZipAES.randomSalt(.aes256)
                let a = try WinZipAES(password: password!, salt: salt, strength: .aes256, encrypting: true)
                try handle.write(contentsOf: Data(salt + a.passwordVerifier))
                aes = a
            } else if useZC {
                var c = ZipCryptoCipher(password: password!)
                var head = [UInt8](repeating: 0, count: 12)
                _ = SecRandomCopyBytes(kSecRandomDefault, 11, &head)
                head[11] = UInt8(crc.value >> 24)
                try handle.write(contentsOf: c.encrypt(Data(head)))
                zc = c
            }

            var runningCRC = CRC32()
            let native = chosen == .deflate && level != .normal
                ? try NativeCodec(.deflateEncode, level: level.pick(1, 6, 9)) : nil
            let deflater = chosen == .deflate && native == nil ? try DeflateStream(.compress) : nil
            func put(_ data: Data) throws {
                guard !data.isEmpty else { return }
                var out = data
                if let a = aes { out = a.process(out) }
                if zc != nil { out = zc!.encrypt(out) }
                try handle.write(contentsOf: out)
            }
            let h = try open()
            defer { try? h.close() }
            while let block = try h.read(upToCount: chunk), !block.isEmpty {
                try progress?.check()
                runningCRC.update(block)
                if let native {
                    try native.process(block) { try put($0) }
                } else if let df = deflater {
                    try put(try df.process(block))
                } else {
                    try put(block)
                }
                if attempt == 0 { onBytes?(block.count) }
            }
            if let native { try native.process(Data(), final: true) { try put($0) } }
            if let df = deflater { try put(try df.process(Data(), final: true)) }
            if let a = aes { try handle.write(contentsOf: Data(a.authCode())) }

            let end = try handle.offset()
            rec.csize = end - dataStart
            rec.crc = useAES ? 0 : runningCRC.value
            let overhead: UInt64 = useAES ? 28 : (useZC ? 12 : 0)
            // dati incomprimibili: si riscrive come Store
            if chosen == .deflate && rec.csize > size + overhead && attempt == 0 {
                chosen = .store
                continue
            }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: localHeader(rec, zip64: zip64))
            try handle.seek(toOffset: end)
            break
        }
        central.append(rec)
    }

    // MARK: Intestazioni

    private func extras(_ rec: Central, local: Bool, zip64: Bool) -> Data {
        var w = ByteWriter()
        if local && zip64 {
            w.u16(0x0001); w.u16(16); w.u64(rec.usize); w.u64(rec.csize)
        } else if !local {
            var z = ByteWriter()
            if rec.usize >= 0xFFFF_FFFF { z.u64(rec.usize) }
            if rec.csize >= 0xFFFF_FFFF { z.u64(rec.csize) }
            if rec.offset >= 0xFFFF_FFFF { z.u64(rec.offset) }
            if !z.data.isEmpty { w.u16(0x0001); w.u16(UInt16(z.data.count)); w.bytes(z.data) }
        }
        // ora di modifica Unix
        w.u16(0x5455); w.u16(5); w.u8(1)
        w.u32(UInt32(truncatingIfNeeded: Int64(rec.mtime.timeIntervalSince1970)))
        if rec.aes {
            w.u16(0x9901); w.u16(7); w.u16(2); w.bytes([0x41, 0x45]); w.u8(3); w.u16(rec.actualMethod)
        }
        return w.data
    }

    private func versionNeeded(_ rec: Central, zip64: Bool) -> UInt16 {
        if rec.aes { return 51 }
        if zip64 { return 45 }
        return 20
    }

    private func localHeader(_ rec: Central, zip64: Bool) -> Data {
        var w = ByteWriter()
        let ex = extras(rec, local: true, zip64: zip64)
        w.u32(0x04034b50)
        w.u16(versionNeeded(rec, zip64: zip64))
        w.u16(rec.flags)
        w.u16(rec.method)
        w.u16(rec.time); w.u16(rec.date)
        w.u32(rec.crc)
        w.u32(zip64 ? 0xFFFF_FFFF : UInt32(truncatingIfNeeded: rec.csize))
        w.u32(zip64 ? 0xFFFF_FFFF : UInt32(truncatingIfNeeded: rec.usize))
        w.u16(UInt16(rec.name.count)); w.u16(UInt16(ex.count))
        w.bytes(rec.name); w.bytes(ex)
        return w.data
    }

    /// Scrive la directory centrale e chiude l'archivio.
    func finish(comment: String = "") throws {
        let cdStart = try handle.offset()
        var cd = ByteWriter()
        for rec in central {
            let big = rec.usize >= 0xFFFF_FFFF || rec.csize >= 0xFFFF_FFFF || rec.offset >= 0xFFFF_FFFF
            let ex = extras(rec, local: false, zip64: big)
            cd.u32(0x02014b50)
            cd.u16(0x0300 | 63)
            cd.u16(versionNeeded(rec, zip64: big))
            cd.u16(rec.flags); cd.u16(rec.method)
            cd.u16(rec.time); cd.u16(rec.date)
            cd.u32(rec.crc)
            cd.u32(rec.csize >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(rec.csize))
            cd.u32(rec.usize >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(rec.usize))
            cd.u16(UInt16(rec.name.count)); cd.u16(UInt16(ex.count)); cd.u16(0)
            cd.u16(0); cd.u16(0)
            let dosDir: UInt32 = rec.mode & 0o170000 == 0o040000 ? 0x10 : 0
            cd.u32(UInt32(rec.mode) << 16 | dosDir)
            cd.u32(rec.offset >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(rec.offset))
            cd.bytes(rec.name); cd.bytes(ex)
            if cd.data.count > 4 << 20 { try handle.write(contentsOf: cd.data); cd.data.removeAll(keepingCapacity: true) }
        }
        try handle.write(contentsOf: cd.data)
        let cdEnd = try handle.offset()
        try handle.write(contentsOf: Self.endRecords(count: UInt64(central.count), cdStart: cdStart, cdSize: cdEnd - cdStart,
                                                     comment: Data(comment.utf8)))
        try handle.synchronize()
        try handle.close()
    }

    /// Record di chiusura dell'archivio (Zip64 se serve). La directory centrale va da `cdStart` a `cdStart + cdSize`.
    static func endRecords(count: UInt64, cdStart: UInt64, cdSize: UInt64, comment: Data) -> Data {
        let cdEnd = cdStart + cdSize
        let needs64 = count >= 0xFFFF || cdSize >= 0xFFFF_FFFF || cdStart >= 0xFFFF_FFFF
        var w = ByteWriter()
        if needs64 {
            w.u32(0x06064b50); w.u64(44); w.u16(0x0300 | 63); w.u16(45); w.u32(0); w.u32(0)
            w.u64(count); w.u64(count); w.u64(cdSize); w.u64(cdStart)
            w.u32(0x07064b50); w.u32(0); w.u64(cdEnd); w.u32(1)
        }
        let c = Data(comment.prefix(0xFFFF))
        w.u32(0x06054b50); w.u16(0); w.u16(0)
        w.u16(needs64 ? 0xFFFF : UInt16(count)); w.u16(needs64 ? 0xFFFF : UInt16(count))
        w.u32(needs64 ? 0xFFFF_FFFF : UInt32(cdSize)); w.u32(needs64 ? 0xFFFF_FFFF : UInt32(cdStart))
        w.u16(UInt16(c.count)); w.bytes(c)
        return w.data
    }
}
