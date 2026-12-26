import Foundation
import Compression
import SWCompression

/// Quanto comprimere: più lento e più piccolo, o viceversa.
enum CompressionLevel: String, CaseIterable, Identifiable, Codable {
    case fast, normal, best
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fast: return "Veloce"
        case .normal: return "Normale"
        case .best: return "Massima"
        }
    }

    /// Il valore corrispondente nella scala di un codec.
    func pick(_ fast: Int, _ normal: Int, _ best: Int) -> Int {
        switch self {
        case .fast: return fast
        case .normal: return normal
        case .best: return best
        }
    }
}

/// Decompressione dei flussi a file singolo.
/// GZip, LZFSE e Brotli con il framework Compression; XZ, LZMA, LZIP, BZip2 e Zstandard con le librerie
/// C incluse, sempre in streaming; LZ4 e Zlib in memoria (SWCompression).
enum StreamCodecs {
    /// Decomprime `src` in `dst`. Restituisce il nome originale memorizzato nel flusso, se presente.
    @discardableResult
    static func decompress(_ format: ArchiveFormat, from src: URL, to dst: URL, progress: ArchiveProgress) throws -> String? {
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: dst) else { throw ArchiveError.io("impossibile scrivere \(dst.lastPathComponent)") }
        defer { try? out.close() }
        let input = try RandomAccessFile(url: src)
        let total = Double(max(1, input.size))
        switch format {
        case .gzip:
            return try gunzip(input, out: out, progress: progress, total: total)
        case .xz, .lzma, .lzip:
            try native(input, .lzmaDecode, out: out, progress: progress, total: total)
        case .lzfse:
            try appleStream(input, algorithm: COMPRESSION_LZFSE, out: out, progress: progress, total: total)
        case .brotli:
            try appleStream(input, algorithm: COMPRESSION_BROTLI, out: out, progress: progress, total: total)
        case .zlib:
            let d = try Data(contentsOf: src, options: .mappedIfSafe)
            try out.write(contentsOf: try ZlibArchive.unarchive(archive: d))
        case .bzip2:
            try native(input, .bzip2Decode, out: out, progress: progress, total: total)
        case .zstd:
            try native(input, .zstdDecode, out: out, progress: progress, total: total)
        case .pbzx:
            try pbzx(input, out: out, progress: progress, total: total)
        case .lz4:
            for part in try LZ4.multiDecompress(data: try Data(contentsOf: src, options: .mappedIfSafe)) {
                try out.write(contentsOf: part)
            }
        case .unixCompress:
            try out.write(contentsOf: try UnixCompress.decompress(try Data(contentsOf: src, options: .mappedIfSafe)))
        default:
            throw ArchiveError.unsupported(format.displayName)
        }
        progress.update(1)
        return nil
    }

    /// Codec C incluso, in streaming.
    private static func native(_ input: RandomAccessFile, _ kind: NativeCodec.Kind, level: Int = 0, out: FileHandle,
                               progress: ArchiveProgress, total: Double) throws {
        let codec = try NativeCodec(kind, level: level)
        try input.handle.seek(toOffset: 0)
        var read: UInt64 = 0
        while !codec.finished {
            try progress.check()
            let d = try input.handle.read(upToCount: 1 << 20) ?? Data()
            read += UInt64(d.count)
            try codec.process(d, final: d.isEmpty || read >= input.size) { try out.write(contentsOf: $0) }
            progress.update(Double(read) / total)
            if d.isEmpty { break }
        }
    }

    /// PBZX (Payload dei .pkg, Content dei .xip): blocchi XZ o non compressi con intestazione big-endian.
    private static func pbzx(_ input: RandomAccessFile, out: FileHandle, progress: ArchiveProgress, total: Double) throws {
        func big(_ at: UInt64) throws -> UInt64 { [UInt8](try input.read(at: at, count: 8)).reduce(0) { $0 << 8 | UInt64($1) } }
        guard input.size >= 12, try input.read(at: 0, count: 4) == Data("pbzx".utf8) else { throw ArchiveError.corrupted("firma PBZX mancante") }
        var pos: UInt64 = 12
        while pos + 16 <= input.size {
            try progress.check()
            let plain = try big(pos), stored = try big(pos + 8)
            pos += 16
            guard stored <= input.size - pos, stored <= 1 << 30 else { throw ArchiveError.corrupted("blocco PBZX fuori dal file") }
            let block = try input.read(at: pos, count: Int(stored))
            pos += stored
            if plain == stored {
                try out.write(contentsOf: block)
            } else {
                try NativeCodec(.lzmaDecode).process(block, final: true) { try out.write(contentsOf: $0) }
            }
            progress.update(Double(pos) / total)
        }
    }

    private static func appleStream(_ input: RandomAccessFile, algorithm: compression_algorithm, out: FileHandle,
                                    progress: ArchiveProgress, total: Double) throws {
        let codec = try DeflateStream(.decompress, algorithm: algorithm)
        try input.handle.seek(toOffset: 0)
        var read: UInt64 = 0
        while let d = try input.handle.read(upToCount: 1 << 20), !d.isEmpty {
            try progress.check()
            read += UInt64(d.count)
            try out.write(contentsOf: try codec.process(d, final: read == input.size))
            progress.update(Double(read) / total)
        }
        if !codec.finished { try out.write(contentsOf: try codec.process(Data(), final: true)) }
    }

    /// GZip in streaming con più membri concatenati e verifica CRC/lunghezza.
    private static func gunzip(_ input: RandomAccessFile, out: FileHandle, progress: ArchiveProgress, total: Double) throws -> String? {
        var pos: UInt64 = 0
        var firstName: String?
        var pending = Data()
        func fill(_ n: Int) throws -> Bool {
            while pending.count < n {
                try input.handle.seek(toOffset: pos)
                guard let d = try input.handle.read(upToCount: 1 << 20), !d.isEmpty else { return false }
                pos += UInt64(d.count)
                pending.append(d)
            }
            return true
        }
        var member = 0
        while try fill(10) {
            let h = [UInt8](pending.prefix(10))
            guard h[0] == 0x1F, h[1] == 0x8B else {
                if member > 0 { break } // spazzatura in coda
                throw ArchiveError.corrupted("intestazione GZip non valida")
            }
            guard h[2] == 8 else { throw ArchiveError.unsupported("metodo GZip \(h[2])") }
            let flags = h[3]
            var off = 10
            if flags & 4 != 0 {
                guard try fill(off + 2) else { throw ArchiveError.corrupted("GZip troncato") }
                off += 2 + (Int(pending[pending.startIndex + off]) | Int(pending[pending.startIndex + off + 1]) << 8)
            }
            func skipZ(_ capture: Bool) throws -> String? {
                var bytes: [UInt8] = []
                while true {
                    guard try fill(off + 1) else { throw ArchiveError.corrupted("GZip troncato") }
                    let c = pending[pending.startIndex + off]
                    off += 1
                    if c == 0 { break }
                    if capture { bytes.append(c) }
                }
                return capture ? (String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1)) : nil
            }
            if flags & 8 != 0 { let n = try skipZ(true); if member == 0 { firstName = n } }
            if flags & 16 != 0 { _ = try skipZ(false) }
            if flags & 2 != 0 { off += 2 }
            guard try fill(off) else { throw ArchiveError.corrupted("GZip troncato") }
            pending.removeFirst(off)

            let codec = try DeflateStream(.decompress)
            var crc = CRC32()
            var size: UInt32 = 0
            while !codec.finished {
                try progress.check()
                if pending.isEmpty, !(try fill(1)) { throw ArchiveError.corrupted("GZip troncato") }
                // si passa un blocco alla volta: il codec si ferma alla fine del membro
                let block = Data(pending.prefix(64 * 1024))
                let (outData, consumed) = try codec.processCounting(block)
                pending.removeFirst(consumed)
                if !outData.isEmpty {
                    crc.update(outData)
                    size &+= UInt32(truncatingIfNeeded: outData.count)
                    try out.write(contentsOf: outData)
                }
                progress.update(Double(pos - UInt64(pending.count)) / total)
            }
            guard try fill(8) else { throw ArchiveError.corrupted("coda GZip mancante") }
            var r = ByteReader(pending.prefix(8))
            let storedCRC = try r.u32(), storedSize = try r.u32()
            pending.removeFirst(8)
            guard storedCRC == crc.value, storedSize == size else { throw ArchiveError.crcMismatch(firstName ?? "flusso GZip") }
            member += 1
        }
        return firstName
    }

    // MARK: Compressione

    static func compress(_ format: ArchiveFormat, from src: URL, to dst: URL, level: CompressionLevel = .normal,
                         progress: ArchiveProgress) throws {
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: dst) else { throw ArchiveError.io("impossibile scrivere \(dst.lastPathComponent)") }
        defer { try? out.close() }
        let input = try RandomAccessFile(url: src)
        let total = Double(max(1, input.size))
        switch format {
        case .gzip:
            var w = ByteWriter()
            w.bytes([0x1F, 0x8B, 8, 8])
            w.u32(UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970)))
            w.bytes([0, 3])
            w.bytes(Data(src.lastPathComponent.utf8)); w.u8(0)
            try out.write(contentsOf: w.data)
            let codec = try NativeCodec(.deflateEncode, level: level.pick(1, 6, 9))
            var crc = CRC32()
            var read: UInt64 = 0
            try input.handle.seek(toOffset: 0)
            while let d = try input.handle.read(upToCount: 1 << 20), !d.isEmpty {
                try progress.check()
                crc.update(d)
                read += UInt64(d.count)
                try codec.process(d) { try out.write(contentsOf: $0) }
                progress.update(Double(read) / total)
            }
            try codec.process(Data(), final: true) { try out.write(contentsOf: $0) }
            var t = ByteWriter()
            t.u32(crc.value); t.u32(UInt32(truncatingIfNeeded: read))
            try out.write(contentsOf: t.data)
        case .xz:
            // oltre il livello 7 la codifica richiede troppa memoria per un telefono
            try native(input, .xzEncode, level: level.pick(1, 6, 7), out: out, progress: progress, total: total)
        case .zstd:
            try native(input, .zstdEncode, level: level.pick(1, 6, 19), out: out, progress: progress, total: total)
        case .lzfse:
            let codec = try DeflateStream(.compress, algorithm: COMPRESSION_LZFSE)
            var read: UInt64 = 0
            try input.handle.seek(toOffset: 0)
            while let d = try input.handle.read(upToCount: 1 << 20), !d.isEmpty {
                try progress.check()
                read += UInt64(d.count)
                try out.write(contentsOf: try codec.process(d))
                progress.update(Double(read) / total)
            }
            try out.write(contentsOf: try codec.process(Data(), final: true))
        case .bzip2:
            try native(input, .bzip2Encode, level: level.pick(1, 9, 9), out: out, progress: progress, total: total)
        case .lz4:
            try out.write(contentsOf: LZ4.compress(data: try Data(contentsOf: src, options: .mappedIfSafe)))
        case .zlib:
            try out.write(contentsOf: ZlibArchive.archive(data: try Data(contentsOf: src, options: .mappedIfSafe)))
        default:
            throw ArchiveError.unsupported("compressione \(format.displayName)")
        }
        progress.update(1)
    }
}
