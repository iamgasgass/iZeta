import Foundation

/// Voce della directory centrale di un archivio ZIP.
struct ZipEntryRecord {
    var name: String
    var rawName: Data
    var flags: UInt16
    var method: UInt16
    var dosTime: UInt16
    var dosDate: UInt16
    var crc: UInt32
    var compressedSize: UInt64
    var uncompressedSize: UInt64
    var localHeaderOffset: UInt64
    var versionMadeBy: UInt16
    var externalAttributes: UInt32
    var modified: Date?
    var comment: String
    var aesStrength: WinZipAES.Strength?
    var aesVendorVersion: UInt16 = 0
    var aesActualMethod: UInt16 = 0
    /// Campi originali, conservati per riscrivere la voce senza ricomprimerla.
    var versionNeeded: UInt16 = 20
    var internalAttributes: UInt16 = 0
    var rawExtra = Data()
    var rawComment = Data()

    var isEncrypted: Bool { flags & 1 != 0 }
    var hasUTF8Flag: Bool { flags & 0x800 != 0 }
    var unixMode: UInt16? { versionMadeBy >> 8 == 3 ? UInt16(externalAttributes >> 16) : nil }
    var isDirectory: Bool {
        if name.hasSuffix("/") { return true }
        if let m = unixMode, m & 0xF000 == 0x4000 { return true }
        return externalAttributes & 0x10 != 0 && uncompressedSize == 0
    }
    var isSymlink: Bool { (unixMode ?? 0) & 0xF000 == 0xA000 }
    var effectiveMethod: UInt16 { method == 99 ? aesActualMethod : method }

    var methodName: String {
        let base: String
        switch effectiveMethod {
        case 0: base = "Store"
        case 8: base = "Deflate"
        case 9: base = "Deflate64"
        case 12: base = "BZip2"
        case 14: base = "LZMA"
        case 20, 93: base = "Zstandard"
        case 95: base = "XZ"
        case 98: base = "PPMd"
        default: base = "Metodo \(effectiveMethod)"
        }
        if let s = aesStrength { return base + " + AES-\(s.keyLength * 8)" }
        return isEncrypted ? base + " + ZipCrypto" : base
    }
}

final class ZipReader {
    let url: URL
    private let file: RandomAccessFile
    private(set) var entries: [ZipEntryRecord] = []
    private(set) var comment = ""
    /// Commento originale, byte per byte.
    private(set) var rawComment = Data()
    private var baseOffset: UInt64 = 0
    /// Codifica per i nomi senza il flag UTF-8 (nil = automatica).
    let legacyEncoding: String.Encoding?
    /// ZIP diviso e riunito: posizione iniziale di ogni parte nel file.
    private let partStarts: [UInt64]?

    init(url: URL, legacyEncoding: String.Encoding? = nil, partStarts: [UInt64]? = nil) throws {
        self.partStarts = partStarts
        self.url = url
        self.legacyEncoding = legacyEncoding
        file = try RandomAccessFile(url: url)
        try readCentralDirectory()
    }

    static let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))

    func decodeName(_ raw: Data, utf8Flag: Bool) -> String {
        if utf8Flag, let s = String(data: raw, encoding: .utf8) { return s }
        if let enc = legacyEncoding, let s = String(data: raw, encoding: enc) { return s }
        if let s = String(data: raw, encoding: .utf8) { return s }
        return String(data: raw, encoding: Self.cp437) ?? String(decoding: raw, as: UTF8.self)
    }

    // MARK: Directory centrale

    private func readCentralDirectory() throws {
        guard file.size >= 22 else { throw ArchiveError.corrupted("file troppo piccolo per essere uno ZIP") }
        let tailLen = Int(min(file.size, 65_557))
        let tailStart = file.size - UInt64(tailLen)
        let tail = try file.read(at: tailStart, count: tailLen)
        var eocdIndex: Int?
        tail.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var i = tailLen - 22
            while i >= 0 {
                if b[i] == 0x50 && b[i + 1] == 0x4B && b[i + 2] == 0x05 && b[i + 3] == 0x06 { eocdIndex = i; return }
                i -= 1
            }
        }
        guard let ei = eocdIndex else { throw ArchiveError.corrupted("directory centrale non trovata") }
        var r = ByteReader(tail, at: ei + 4)
        let thisDisk = try r.u16()
        var cdDisk = UInt32(try r.u16())
        _ = try r.u16()
        if partStarts == nil, thisDisk != 0, thisDisk != 0xFFFF {
            throw ArchiveError.io("Questo ZIP è diviso in più parti: metti nella stessa cartella anche i file .z01, .z02…")
        }
        var count = UInt64(try r.u16())
        var cdSize = UInt64(try r.u32())
        var cdOffset = UInt64(try r.u32())
        let commentLen = Int(try r.u16())
        if let c = try? r.bytes(min(commentLen, r.remaining)) {
            rawComment = c
            comment = decodeName(c, utf8Flag: false)
        }
        let eocdPos = tailStart + UInt64(ei)

        // Zip64
        /// Dove finisce davvero la directory centrale.
        var directoryEnd = eocdPos
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF, eocdPos >= 20 {
            let loc = try file.read(at: eocdPos - 20, count: 20)
            var lr = ByteReader(loc)
            if try lr.u32() == 0x07064b50 {
                let z64Disk = try lr.u32()
                let stored = try lr.u64() &+ partStart(z64Disk)
                // la posizione scritta non vale se davanti allo ZIP c'è un programma: il record precede il suo localizzatore
                var found: Data?
                for position in [stored, eocdPos >= 76 ? eocdPos - 76 : 0] where file.size >= 56 && position <= file.size - 56 {
                    let d = try file.read(at: position, count: 56)
                    if d.prefix(4) == Data([0x50, 0x4B, 0x06, 0x06]) {
                        found = d
                        directoryEnd = position
                        break
                    }
                }
                guard let found else { throw ArchiveError.corrupted("record Zip64 non valido") }
                var zr = ByteReader(found, at: 4)
                try zr.skip(8 + 2 + 2 + 4)
                cdDisk = try zr.u32()
                try zr.skip(8)
                count = try zr.u64()
                cdSize = try zr.u64()
                cdOffset = try zr.u64()
            }
        }

        // archivi con dati in testa (autoestraenti)
        guard cdOffset <= file.size, cdSize <= file.size else { throw ArchiveError.corrupted("directory centrale fuori dal file") }
        cdOffset += partStart(cdDisk)
        let expectedEnd = cdOffset + cdSize
        if partStarts == nil, directoryEnd > expectedEnd { baseOffset = directoryEnd - expectedEnd }
        guard cdOffset + baseOffset + cdSize <= file.size else { throw ArchiveError.corrupted("directory centrale fuori dal file") }
        let cd = try file.read(at: cdOffset + baseOffset, count: Int(cdSize))
        var cr = ByteReader(cd)
        var list: [ZipEntryRecord] = []
        list.reserveCapacity(Int(min(count, 1_000_000)))
        while cr.remaining >= 46 {
            guard try cr.u32() == 0x02014b50 else { break }
            let madeBy = try cr.u16()
            let needed = try cr.u16()
            let flags = try cr.u16()
            let method = try cr.u16()
            let time = try cr.u16()
            let date = try cr.u16()
            let crc = try cr.u32()
            var csize = UInt64(try cr.u32())
            var usize = UInt64(try cr.u32())
            let nameLen = Int(try cr.u16())
            let extraLen = Int(try cr.u16())
            let commentLen = Int(try cr.u16())
            var disk = UInt32(try cr.u16())
            let internalAttributes = try cr.u16()
            let ext = try cr.u32()
            var offset = UInt64(try cr.u32())
            let rawName = try cr.bytes(nameLen)
            let extra = try cr.bytes(extraLen)
            let ecomment = try cr.bytes(commentLen)

            var rec = ZipEntryRecord(name: "", rawName: rawName, flags: flags, method: method, dosTime: time, dosDate: date,
                                     crc: crc, compressedSize: csize, uncompressedSize: usize, localHeaderOffset: offset,
                                     versionMadeBy: madeBy, externalAttributes: ext,
                                     modified: DOSDate.decode(date: date, time: time),
                                     comment: decodeName(ecomment, utf8Flag: flags & 0x800 != 0))
            var unicodePath: String?
            var er = ByteReader(extra)
            while er.remaining >= 4 {
                let tag = try er.u16()
                let len = Int(try er.u16())
                guard er.remaining >= len else { break }
                var fr = ByteReader(try er.bytes(len))
                switch tag {
                case 0x0001:
                    if usize == 0xFFFF_FFFF, fr.remaining >= 8 { usize = try fr.u64() }
                    if csize == 0xFFFF_FFFF, fr.remaining >= 8 { csize = try fr.u64() }
                    if offset == 0xFFFF_FFFF, fr.remaining >= 8 { offset = try fr.u64() }
                    if disk == 0xFFFF, fr.remaining >= 4 { disk = try fr.u32() }
                case 0x9901:
                    if fr.remaining >= 7 {
                        rec.aesVendorVersion = try fr.u16()
                        _ = try fr.u16()
                        rec.aesStrength = WinZipAES.Strength(rawValue: try fr.u8())
                        rec.aesActualMethod = try fr.u16()
                    }
                case 0x5455:
                    if fr.remaining >= 5, try fr.u8() & 1 != 0 {
                        rec.modified = Date(timeIntervalSince1970: TimeInterval(Int32(bitPattern: try fr.u32())))
                    }
                case 0x7075:
                    if fr.remaining > 5 {
                        try fr.skip(5)
                        unicodePath = String(data: try fr.bytes(fr.remaining), encoding: .utf8)
                    }
                default: break
                }
            }
            guard max(csize, usize, offset) < 1 << 60 else { throw ArchiveError.corrupted("dimensioni non valide nella directory centrale") }
            rec.compressedSize = csize
            rec.uncompressedSize = usize
            rec.localHeaderOffset = offset + partStart(disk)
            rec.versionNeeded = needed
            rec.internalAttributes = internalAttributes
            rec.rawExtra = extra
            rec.rawComment = ecomment
            rec.name = (unicodePath ?? decodeName(rawName, utf8Flag: flags & 0x800 != 0)).replacingOccurrences(of: "\\", with: "/")
            list.append(rec)
        }
        entries = list
    }

    private func partStart(_ disk: UInt32) -> UInt64 {
        guard let partStarts, Int(disk) < partStarts.count else { return 0 }
        return partStarts[Int(disk)]
    }

    /// Lettura diretta, con posizioni relative all'inizio dello ZIP (per la copia delle voci).
    func rawBytes(at offset: UInt64, count: Int) throws -> Data { try file.read(at: offset + baseOffset, count: count) }

    // MARK: Estrazione

    /// Verifica rapida della password sulla prima voce cifrata.
    func checkPassword(_ password: String) -> Bool {
        guard let e = entries.first(where: { $0.isEncrypted && !$0.isDirectory }) else { return true }
        do {
            let start = try dataStart(of: e)
            if let s = e.aesStrength {
                let header = try file.read(at: start, count: s.saltLength + 2)
                let aes = try WinZipAES(password: password, salt: Array(header.prefix(s.saltLength)), strength: s, encrypting: false)
                return aes.passwordVerifier == Array(header.suffix(2))
            }
            // ZipCrypto: il controllo a un byte ha falsi positivi (1/256); si verifica la voce più piccola per intero
            let smallest = entries.filter { $0.isEncrypted && !$0.isDirectory && $0.aesStrength == nil }
                .min { $0.compressedSize < $1.compressedSize } ?? e
            _ = try extractData(smallest, password: password, limit: 4 * 1024 * 1024)
            return true
        } catch {
            return false
        }
    }

    private func dataStart(of e: ZipEntryRecord) throws -> UInt64 {
        let off = e.localHeaderOffset + baseOffset
        let h = try file.read(at: off, count: 30)
        var r = ByteReader(h)
        guard try r.u32() == 0x04034b50 else { throw ArchiveError.corrupted("intestazione locale non valida per «\(e.name)»") }
        try r.skip(22)
        let n = UInt64(try r.u16()), x = UInt64(try r.u16())
        return off + 30 + n + x
    }

    /// Intestazione di uno ZIP con una sola voce in chiaro, da far leggere a libarchive (PPMd).
    private static func singleEntryHeader(_ e: ZipEntryRecord, compressedSize: UInt64) throws -> Data {
        guard compressedSize < 0xFFFF_FFFF, e.uncompressedSize < 0xFFFF_FFFF else {
            throw ArchiveError.unsupported("PPMd oltre i 4 GB per «\(e.name)»")
        }
        let name = Data("voce".utf8)
        // con AE-2 il CRC è zero: si lascia calcolare a chi estrae
        var w = ByteWriter()
        w.u32(0x04034b50); w.u16(63); w.u16(0); w.u16(98); w.u16(0); w.u16(0x21)
        w.u32(e.crc); w.u32(UInt32(compressedSize)); w.u32(UInt32(e.uncompressedSize))
        w.u16(UInt16(name.count)); w.u16(0)
        w.bytes(name)
        return w.data
    }

    /// Estrae una voce in memoria (anteprime, file piccoli).
    func extractData(_ e: ZipEntryRecord, password: String?, limit: Int = .max) throws -> Data {
        var out = Data()
        try extract(e, password: password, progress: nil) { chunk in
            out.append(chunk)
            if out.count > limit { throw ArchiveError.io("file troppo grande per l'anteprima") }
        }
        return out
    }

    /// Estrae una voce in streaming verso `sink`.
    func extract(_ e: ZipEntryRecord, password: String?, progress: ((Int) -> Void)?, sink: (Data) throws -> Void) throws {
        if e.isDirectory { return }
        var pos = try dataStart(of: e)
        var remaining = e.compressedSize
        guard pos + remaining <= file.size else { throw ArchiveError.corrupted("dati di «\(e.name)» fuori dal file") }

        var aes: WinZipAES?
        var zc: ZipCryptoCipher?
        if e.isEncrypted {
            guard let password, !password.isEmpty else { throw ArchiveError.passwordRequired }
            if let s = e.aesStrength {
                let header = try file.read(at: pos, count: s.saltLength + 2)
                let a = try WinZipAES(password: password, salt: Array(header.prefix(s.saltLength)), strength: s, encrypting: false)
                guard a.passwordVerifier == Array(header.suffix(2)) else { throw ArchiveError.wrongPassword }
                aes = a
                pos += UInt64(s.saltLength + 2)
                guard remaining >= UInt64(s.saltLength + 12) else { throw ArchiveError.corrupted("voce AES troppo corta") }
                remaining -= UInt64(s.saltLength + 12)
            } else if e.flags & 0x40 != 0 {
                throw ArchiveError.unsupported("cifratura forte PKWARE")
            } else {
                var c = ZipCryptoCipher(password: password)
                let header = c.decrypt(try file.read(at: pos, count: 12))
                let check = e.flags & 0x8 != 0 ? UInt8(e.dosTime >> 8) : UInt8(e.crc >> 24)
                guard header[11] == check else { throw ArchiveError.wrongPassword }
                zc = c
                pos += 12
                guard remaining >= 12 else { throw ArchiveError.corrupted("voce cifrata troppo corta") }
                remaining -= 12
            }
        }

        var crc = CRC32()
        let method = e.effectiveMethod
        var inflater: DeflateStream?
        var codec: NativeCodec?
        /// Metodi che leggono da file: i dati (già decifrati) passano da un file temporaneo.
        var spool: (url: URL, handle: FileHandle)?
        defer {
            if let spool {
                try? spool.handle.close()
                try? FileManager.default.removeItem(at: spool.url)
            }
        }
        switch method {
        case 0: break
        case 8: inflater = try DeflateStream(.decompress)
        case 12: codec = try NativeCodec(.bzip2Decode)
        case 14: codec = try NativeCodec(.zipLzmaDecode)
        case 20, 93: codec = try NativeCodec(.zstdDecode)
        case 95: codec = try NativeCodec(.lzmaDecode)
        case 9, 98:
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            let h = try FileHandle(forUpdating: tmp)
            spool = (tmp, h)
            if method == 98 { try h.write(contentsOf: Self.singleEntryHeader(e, compressedSize: remaining)) }
        default: throw ArchiveError.unsupported("metodo di compressione \(e.methodName) per «\(e.name)»")
        }

        var written: UInt64 = 0
        func emit(_ chunk: Data) throws {
            var d = chunk
            if method == 14 {
                // senza marcatore di fine il decodificatore LZMA può produrre byte in eccesso
                d = Data(d.prefix(Int(min(UInt64(d.count), e.uncompressedSize - min(written, e.uncompressedSize)))))
            }
            guard !d.isEmpty else { return }
            written += UInt64(d.count)
            crc.update(d)
            try sink(d)
        }

        let chunk = 1 << 20
        try file.handle.seek(toOffset: pos)
        while remaining > 0 {
            let n = Int(min(UInt64(chunk), remaining))
            guard var data = try file.handle.read(upToCount: n), data.count == n else { throw ArchiveError.corrupted("fine del file inattesa") }
            remaining -= UInt64(n)
            if let a = aes { data = a.process(data) }
            if zc != nil { data = zc!.decrypt(data) }
            switch method {
            case 0: try emit(data)
            case 8: try emit(try inflater!.process(data, final: remaining == 0))
            case 9, 98: try spool!.handle.write(contentsOf: data)
            default:
                do { try codec!.process(data, final: remaining == 0) { try emit($0) } } catch ArchiveError.corrupted(_)
                    where method == 14 && written >= e.uncompressedSize {}
            }
            progress?(n)
        }
        if method == 8, let inf = inflater, !inf.finished { try emit(try inf.process(Data(), final: true)) }
        if let spool, method == 9 {
            try spool.handle.seek(toOffset: 0)
            try Deflate64.decompress(spool.handle) { try emit($0) }
        } else if let spool {
            try spool.handle.synchronize()
            let inner = try NativeArchiveReader(url: spool.url, format: .zip)
            guard let only = inner.entries.first else { throw ArchiveError.corrupted("dati PPMd di «\(e.name)»") }
            try inner.read(only, password: nil, progress: ArchiveProgress()) { try emit($0) }
        }

        if let a = aes {
            let stored = try file.read(at: try dataStart(of: e) + e.compressedSize - 10, count: 10)
            guard Array(stored) == a.authCode() else { throw ArchiveError.crcMismatch(e.name) }
            if e.aesVendorVersion == 1, crc.value != e.crc { throw ArchiveError.crcMismatch(e.name) }
        } else if crc.value != e.crc {
            if e.isEncrypted { throw ArchiveError.wrongPassword }
            throw ArchiveError.crcMismatch(e.name)
        }
    }
}
