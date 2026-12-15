import Foundation

enum ArchiveError: LocalizedError, Equatable {
    case unsupported(String)
    case corrupted(String)
    case passwordRequired
    case wrongPassword
    case crcMismatch(String)
    case cancelled
    case io(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let s): return "Formato non supportato: \(s)"
        case .corrupted(let s): return "Archivio danneggiato: \(s)"
        case .passwordRequired: return "Questo archivio è protetto da password."
        case .wrongPassword: return "Password errata."
        case .crcMismatch(let name): return "Controllo di integrità non superato per «\(name)»."
        case .cancelled: return "Operazione annullata."
        case .io(let s): return s
        }
    }
}

/// Avanzamento condiviso tra il motore e l'interfaccia; consente l'annullamento.
final class ArchiveProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _fraction: Double = 0
    private var _current: String = ""
    private var _cancelled = false
    var onUpdate: ((Double, String) -> Void)?

    var fraction: Double { lock.withLock { _fraction } }
    var current: String { lock.withLock { _current } }
    var isCancelled: Bool { lock.withLock { _cancelled } }

    func cancel() { lock.withLock { _cancelled = true } }

    func update(_ fraction: Double, _ current: String? = nil) {
        let (f, c): (Double, String) = lock.withLock {
            _fraction = min(1, max(0, fraction))
            if let current { _current = current }
            return (_fraction, _current)
        }
        onUpdate?(f, c)
    }

    func check() throws {
        if isCancelled { throw ArchiveError.cancelled }
    }
}
