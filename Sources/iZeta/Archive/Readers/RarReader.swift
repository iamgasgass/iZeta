import Foundation
import UnrarKit

/// RAR 1.5–5.x (anche multivolume e con password) tramite UnrarKit.
final class RarReader: ArchiveReader {
    let format: ArchiveFormat = .rar
    private(set) var entries: [ArchiveEntry] = []
    private var infos: [Int: URKFileInfo] = [:]
    private let url: URL
    private let headerPassword: String?
    private(set) var headersEncrypted = false

    init(url: URL, password: String? = nil) throws {
        self.url = url
        headerPassword = password
        let archive: URKArchive
        do {
            archive = try URKArchive(url: url)
            if let password { archive.password = password }
        } catch {
            throw ArchiveError.corrupted(error.localizedDescription)
        }
        let list: [URKFileInfo]
        do {
            list = try archive.listFileInfo()
        } catch {
            let ns = error as NSError
            if ns.code == URKErrorCode.missingPassword.rawValue || ns.code == URKErrorCode.badPassword.rawValue
                || (archive.isPasswordProtected() && password == nil) {
                headersEncrypted = true
                throw password == nil ? ArchiveError.passwordRequired : ArchiveError.wrongPassword
            }
            throw ArchiveError.corrupted(ns.localizedDescription)
        }
        var seen = Set<String>()
        for info in list {
            let p = ArchiveEntry.normalize(info.filename)
            guard !p.isEmpty, !seen.contains(p) else { continue }
            seen.insert(p)
            let id = entries.count
            var e = ArchiveEntry(id: id, path: p, isDirectory: info.isDirectory, size: info.isDirectory ? 0 : info.uncompressedSize)
            e.compressedSize = info.compressedSize
            e.modified = info.timestamp
            e.isEncrypted = info.isEncryptedWithPassword
            e.crc = UInt32(truncatingIfNeeded: info.crc)
            e.method = info.isDirectory ? nil : Self.methodName(info.compressionMethod)
            infos[id] = info
            entries.append(e)
        }
    }

    private static func methodName(_ m: URKCompressionMethod) -> String {
        switch m {
        case .storage: return "Store"
        case .fastest: return "RAR più veloce"
        case .fast: return "RAR veloce"
        case .normal: return "RAR normale"
        case .good: return "RAR buona"
        case .best: return "RAR massima"
        @unknown default: return "RAR"
        }
    }

    private func open(password: String?) throws -> URKArchive {
        let a = try URKArchive(url: url)
        if let pw = password ?? headerPassword { a.password = pw }
        return a
    }

    func checkPassword(_ password: String) -> Bool {
        guard let a = try? open(password: password) else { return false }
        return a.validatePassword()
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard !entry.isDirectory, let info = infos[entry.id] else { return }
        if entry.isEncrypted && (password ?? headerPassword ?? "").isEmpty { throw ArchiveError.passwordRequired }
        let archive = try open(password: password)
        var sinkError: Error?
        do {
            try withoutActuallyEscaping(sink) { write in
                try archive.extractBufferedData(from: info) { chunk, _ in
                    guard sinkError == nil else { return }
                    do {
                        try progress.check()
                        try write(chunk)
                    } catch {
                        sinkError = error
                        archive.progress?.cancel()
                    }
                }
            }
        } catch {
            if let sinkError { throw sinkError }
            let ns = error as NSError
            if ns.code == URKErrorCode.badPassword.rawValue || ns.code == URKErrorCode.missingPassword.rawValue {
                throw entry.isEncrypted && password == nil ? ArchiveError.passwordRequired : ArchiveError.wrongPassword
            }
            if ns.code == URKErrorCode.badData.rawValue && entry.isEncrypted { throw ArchiveError.wrongPassword }
            throw ArchiveError.corrupted(ns.localizedDescription)
        }
        if let sinkError { throw sinkError }
    }
}
