import Foundation
import IZCodecs

/// Codec a blocchi delle librerie C incluse (Zstandard, BZip2, XZ/LZMA/LZIP, Deflate a livelli).
/// L'uscita passa al `sink` a pezzi: la memoria usata non dipende dalla dimensione del file.
final class NativeCodec {
    enum Kind: Int32 {
        case zstdDecode = 1, zstdEncode = 2, bzip2Decode = 3, bzip2Encode = 4
        /// XZ, LZMA e LZIP, anche concatenati.
        case lzmaDecode = 5
        case xzEncode = 6, deflateEncode = 7
        /// Metodo 14 dei file ZIP, con la sua intestazione.
        case zipLzmaDecode = 8
        case lzmaEncode = 9
        /// Si ferma esattamente alla fine dei dati compressi: quel che segue resta al chiamante.
        case deflateDecode = 10
    }

    private let codec: OpaquePointer
    private let bufferSize = 256 * 1024
    private let buffer: UnsafeMutablePointer<UInt8>
    private(set) var finished = false

    init(_ kind: Kind, level: Int = 0) throws {
        guard let c = iz_codec_new(kind.rawValue, Int32(level)) else {
            throw ArchiveError.io("memoria insufficiente per il codec")
        }
        codec = c
        buffer = .allocate(capacity: bufferSize)
    }

    deinit {
        iz_codec_free(codec)
        buffer.deallocate()
    }

    /// Elabora un blocco e restituisce quanti byte ne ha usati. Con `final` il blocco è l'ultimo e il flusso viene chiuso.
    @discardableResult
    func process(_ input: Data, final: Bool = false, sink: (Data) throws -> Void) throws -> Int {
        if finished { return 0 }
        return try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            let base = raw.bindMemory(to: UInt8.self).baseAddress
            var offset = 0
            while true {
                var used = 0
                var made = 0
                let source: UnsafePointer<UInt8>? = base.map { $0 + offset }
                let r = iz_codec_process(codec, source, raw.count - offset, &used, buffer, bufferSize, &made, final ? 1 : 0)
                offset += used
                if made > 0 { try sink(Data(bytes: buffer, count: made)) }
                if r == IZ_END {
                    finished = true
                    return offset
                }
                if r < 0 { throw Self.error(r) }
                if used == 0 && made == 0 {
                    if final { throw ArchiveError.corrupted("dati compressi incompleti") }
                    return offset
                }
                if !final && offset == raw.count && made < bufferSize { return offset }
            }
        }
    }

    static func error(_ code: Int32) -> ArchiveError {
        switch code {
        case IZ_ERR_MEMORY: return .io("memoria insufficiente per decomprimere questo file")
        case IZ_ERR_UNSUPPORTED: return .unsupported("opzioni di compressione")
        case IZ_ERR_TRUNCATED: return .corrupted("dati compressi incompleti")
        default: return .corrupted("dati compressi non validi")
        }
    }
}

/// Deflate64 (metodo 9 degli ZIP, usato da Windows per i file oltre i 2 GB).
enum Deflate64 {
    private final class Context {
        let input: FileHandle
        let sink: (Data) throws -> Void
        var error: Error?

        init(input: FileHandle, sink: @escaping (Data) throws -> Void) {
            self.input = input
            self.sink = sink
        }
    }

    /// Decomprime dalla posizione corrente di `input` fino alla fine.
    static func decompress(_ input: FileHandle, sink: (Data) throws -> Void) throws {
        try withoutActuallyEscaping(sink) { escapingSink in
            let context = Context(input: input, sink: escapingSink)
            let status = withExtendedLifetime(context) { () -> Int32 in
                iz_inflate64({ raw, buffer, capacity in
                    guard let raw, let buffer else { return -1 }
                    let c = Unmanaged<Context>.fromOpaque(raw).takeUnretainedValue()
                    do {
                        guard let d = try c.input.read(upToCount: capacity), !d.isEmpty else { return 0 }
                        d.copyBytes(to: buffer, count: d.count)
                        return d.count
                    } catch {
                        c.error = error
                        return -1
                    }
                }, { raw, data, length in
                    guard let raw, let data else { return 1 }
                    let c = Unmanaged<Context>.fromOpaque(raw).takeUnretainedValue()
                    do {
                        try c.sink(Data(bytes: data, count: length))
                        return 0
                    } catch {
                        c.error = error
                        return 1
                    }
                }, Unmanaged.passUnretained(context).toOpaque())
            }
            if let e = context.error { throw e }
            if status != IZ_OK { throw NativeCodec.error(status) }
        }
    }
}
