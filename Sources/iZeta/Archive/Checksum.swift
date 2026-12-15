import Foundation
import Compression

/// CRC-32 (polinomio ZIP) calcolato a blocchi.
struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private(set) var raw: UInt32 = 0xFFFFFFFF
    var value: UInt32 { raw ^ 0xFFFFFFFF }

    mutating func update(_ data: Data) {
        var c = raw
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            Self.table.withUnsafeBufferPointer { t in
                for b in buf { c = t[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
            }
        }
        raw = c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c = CRC32()
        c.update(data)
        return c.value
    }

    /// Aggiorna un singolo byte (usato dalla cifratura ZipCrypto).
    static func step(_ crc: UInt32, _ byte: UInt8) -> UInt32 {
        table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
    }
}

/// DEFLATE grezzo (senza intestazione zlib) in streaming tramite il framework Compression.
final class DeflateStream {
    enum Mode { case compress, decompress }

    private var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
                                            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
    private let bufferSize = 256 * 1024
    private let buffer: UnsafeMutablePointer<UInt8>
    private(set) var finished = false

    init(_ mode: Mode, algorithm: compression_algorithm = COMPRESSION_ZLIB) throws {
        buffer = .allocate(capacity: bufferSize)
        let op = mode == .compress ? COMPRESSION_STREAM_ENCODE : COMPRESSION_STREAM_DECODE
        guard compression_stream_init(&stream, op, algorithm) == COMPRESSION_STATUS_OK else {
            buffer.deallocate()
            throw ArchiveError.corrupted("impossibile inizializzare il codec")
        }
    }

    deinit {
        compression_stream_destroy(&stream)
        buffer.deallocate()
    }

    /// Decodifica senza chiudere il flusso e indica quanti byte di `input` sono stati consumati
    /// (si ferma alla fine dei dati compressi: utile per i membri GZip concatenati).
    func processCounting(_ input: Data) throws -> (Data, Int) {
        var output = Data()
        if finished || input.isEmpty { return (output, 0) }
        var consumed = 0
        try input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            stream.src_ptr = src.bindMemory(to: UInt8.self).baseAddress!
            stream.src_size = input.count
            repeat {
                stream.dst_ptr = buffer
                stream.dst_size = bufferSize
                let status = compression_stream_process(&stream, 0)
                let produced = bufferSize - stream.dst_size
                if produced > 0 { output.append(buffer, count: produced) }
                switch status {
                case COMPRESSION_STATUS_OK:
                    if stream.src_size == 0 && stream.dst_size > 0 { consumed = input.count; return }
                    if produced == 0 && stream.dst_size > 0 { consumed = input.count - stream.src_size; return }
                case COMPRESSION_STATUS_END:
                    finished = true
                    consumed = input.count - stream.src_size
                    return
                default:
                    throw ArchiveError.corrupted("dati compressi non validi")
                }
            } while true
        }
        return (output, consumed)
    }

    /// Elabora un blocco. `final` chiude lo stream (compressione) e restituisce i dati residui.
    func process(_ input: Data, final: Bool = false) throws -> Data {
        var output = Data()
        if finished { return output }
        try input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            let base = src.bindMemory(to: UInt8.self).baseAddress
            stream.src_ptr = base ?? UnsafePointer(buffer)
            stream.src_size = input.count
            let flags = final ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            repeat {
                stream.dst_ptr = buffer
                stream.dst_size = bufferSize
                let status = compression_stream_process(&stream, flags)
                let produced = bufferSize - stream.dst_size
                if produced > 0 { output.append(buffer, count: produced) }
                switch status {
                case COMPRESSION_STATUS_OK:
                    if stream.src_size == 0 && (produced == 0 || (!final && stream.dst_size > 0)) { return }
                case COMPRESSION_STATUS_END:
                    finished = true
                    return
                default:
                    throw ArchiveError.corrupted("dati compressi non validi")
                }
            } while true
        }
        return output
    }
}
