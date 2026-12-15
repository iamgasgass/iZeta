import Foundation
import Compression
import SWCompression

/// Decompressione dei flussi a file singolo.
/// GZip, XZ, LZFSE, Brotli e Zlib in streaming (framework Compression); BZip2, LZMA, LZ4 in memoria (SWCompression).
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
        case .xz:
            do {
                try appleStream(input, algorithm: COMPRESSION_LZMA, out: out, progress: progress, total: total)
            } catch ArchiveError.cancelled {
                throw ArchiveError.cancelled
            } catch {
                // filtri non gestiti dal framework (es. BCJ): ripiego su SWCompression
                try out.truncate(atOffset: 0)
                try out.seek(toOffset: 0)
                let d = try XZArchive.splitUnarchive(archive: try Data(contentsOf: src, options: .mappedIfSafe))
                for part in d { try out.write(contentsOf: part) }
            }
        case .lzfse:
            try appleStream(input, algorithm: COMPRESSION_LZFSE, out: out, progress: progress, total: total)
        case .brotli:
            try appleStream(input, algorithm: COMPRESSION_BROTLI, out: out, progress: progress, total: total)
        case .zlib:
            let d = try Data(contentsOf: src, options: .mappedIfSafe)
            try out.write(contentsOf: try ZlibArchive.unarchive(archive: d))
        case .bzip2:
            let d = try Data(contentsOf: src, options: .mappedIfSafe)
            for part in try BZip2.multiDecompress(data: d) { try out.write(contentsOf: part) }
        case .lzma:
            try out.write(contentsOf: try LZMA.decompress(data: try Data(contentsOf: src, options: .mappedIfSafe)))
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
                off += 2 + Int(pending[pending.startIndex + off]) | Int(pending[pending.startIndex + off + 1]) << 8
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

    static func compress(_ format: ArchiveFormat, from src: URL, to dst: URL, progress: ArchiveProgress) throws {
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
            let codec = try DeflateStream(.compress)
            var crc = CRC32()
            var read: UInt64 = 0
            try input.handle.seek(toOffset: 0)
            while let d = try input.handle.read(upToCount: 1 << 20), !d.isEmpty {
                try progress.check()
                crc.update(d)
                read += UInt64(d.count)
                try out.write(contentsOf: try codec.process(d))
                progress.update(Double(read) / total)
            }
            try out.write(contentsOf: try codec.process(Data(), final: true))
            var t = ByteWriter()
            t.u32(crc.value); t.u32(UInt32(truncatingIfNeeded: read))
            try out.write(contentsOf: t.data)
        case .xz, .lzfse:
            let codec = try DeflateStream(.compress, algorithm: format == .xz ? COMPRESSION_LZMA : COMPRESSION_LZFSE)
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
            try out.write(contentsOf: BZip2.compress(data: try Data(contentsOf: src, options: .mappedIfSafe)))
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
