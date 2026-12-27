import Foundation
import Security

/// Elemento di un server remoto.
struct RemoteEntry: Identifiable, Hashable {
    let path: String
    let isDirectory: Bool
    var size: Int64 = 0
    var modified: Date?
    var permissions: UInt16?
    var isSymlink = false
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

/// Server salvato dall'utente. La password sta nel portachiavi, mai qui.
struct RemoteServer: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case smb, sftp, ftp, ftps, webdav, webdavs
        var id: String { rawValue }
        var label: String {
            switch self {
            case .smb: return "SMB (Windows, NAS, Mac)"
            case .sftp: return "SFTP (SSH)"
            case .ftp: return "FTP"
            case .ftps: return "FTPS (FTP con TLS)"
            case .webdav: return "WebDAV (HTTP)"
            case .webdavs: return "WebDAV (HTTPS)"
            }
        }
        var shortLabel: String {
            switch self {
            case .webdav: return "WebDAV"
            case .webdavs: return "WebDAV HTTPS"
            default: return rawValue.uppercased()
            }
        }
        var defaultPort: Int {
            switch self {
            case .smb: return 445
            case .sftp: return 22
            case .ftp, .ftps: return 21
            case .webdav: return 80
            case .webdavs: return 443
            }
        }
        var symbol: String {
            switch self {
            case .smb: return "externaldrive.connected.to.line.below"
            case .sftp: return "lock.shield"
            case .ftp, .ftps: return "arrow.up.arrow.down.circle"
            case .webdav, .webdavs: return "globe"
            }
        }
        /// Vero se password e file viaggiano in chiaro sulla rete.
        var isPlaintext: Bool { self == .ftp || self == .webdav }
    }

    var id = UUID()
    var kind: Kind = .smb
    var name = ""
    var host = ""
    var port: Int?
    var user = ""
    /// Cartella iniziale (per SMB comincia con il nome della condivisione).
    var path = ""
    /// Codifica dei nomi per i server FTP che non usano UTF-8.
    var encoding: FileNameEncoding = .utf8
    /// Accetta certificati TLS non riconosciuti (server domestici con certificato proprio).
    var allowsUntrustedCertificate = false
    /// Impronta della chiave SSH accettata al primo collegamento.
    var hostKey: String?
    var usesPrivateKey = false

    var title: String { name.isEmpty ? host : name }
    var effectivePort: Int { port ?? kind.defaultPort }
}

enum FileNameEncoding: String, Codable, CaseIterable, Identifiable {
    case utf8, latin1, windows1251, gb18030, big5, shiftJIS, eucKR
    var id: String { rawValue }
    var label: String {
        switch self {
        case .utf8: return "Unicode (UTF-8)"
        case .latin1: return "Europa occidentale (Latin-1)"
        case .windows1251: return "Cirillico (Windows-1251)"
        case .gb18030: return "Cinese semplificato (GB18030)"
        case .big5: return "Cinese tradizionale (Big5)"
        case .shiftJIS: return "Giapponese (Shift-JIS)"
        case .eucKR: return "Coreano (EUC-KR)"
        }
    }
    var encoding: String.Encoding {
        func cf(_ e: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
        }
        switch self {
        case .utf8: return .utf8
        case .latin1: return .isoLatin1
        case .windows1251: return .windowsCP1251
        case .gb18030: return cf(.GB_18030_2000)
        case .big5: return cf(.big5)
        case .shiftJIS: return .shiftJIS
        case .eucKR: return cf(.EUC_KR)
        }
    }
}

enum RemoteError: LocalizedError, Equatable {
    case notConnected
    case authentication
    case server(String)
    case untrustedHostKey(fingerprint: String, known: Bool)
    case untrustedCertificate

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Collegamento al server interrotto."
        case .authentication: return "Nome utente o password non accettati dal server."
        case .server(let s): return s
        case .untrustedHostKey(_, let known):
            return known ? "L'identità del server è cambiata." : "Il server non è ancora stato riconosciuto."
        case .untrustedCertificate:
            return "Il certificato del server non è riconosciuto. Se il server è tuo, accettalo nelle impostazioni del collegamento."
        }
    }
}

/// Operazioni comuni a tutti i protocolli. I percorsi sono assoluti, con "/" come separatore.
protocol RemoteFileSystem: AnyObject {
    func connect() async throws
    func disconnect() async
    func list(_ path: String) async throws -> [RemoteEntry]
    func download(_ entry: RemoteEntry, to url: URL, progress: ArchiveProgress) async throws
    /// Carica un file; se esiste già lo sostituisce.
    func upload(_ url: URL, to path: String, progress: ArchiveProgress) async throws
    func makeDirectory(_ path: String) async throws
    /// Elimina un file o una cartella vuota.
    func remove(_ entry: RemoteEntry) async throws
    func rename(_ path: String, to newPath: String) async throws
}

enum RemotePath {
    static func join(_ dir: String, _ name: String) -> String {
        let d = dir.hasSuffix("/") ? String(dir.dropLast()) : dir
        return d + "/" + name
    }
    static func normalize(_ p: String) -> String { "/" + ArchiveEntry.normalize(p) }
    static func parent(_ p: String) -> String {
        let up = (p as NSString).deletingLastPathComponent
        return up.isEmpty ? "/" : up
    }
}

extension RemoteFileSystem {
    /// Scarica un file o una cartella intera dentro `folder`. Restituisce l'elemento creato.
    func downloadTree(_ entry: RemoteEntry, into folder: URL, progress: ArchiveProgress) async throws -> URL {
        try progress.check()
        // un nome ricevuto dal server non deve poter uscire dalla cartella scelta
        let name = entry.name.replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty, name != ".", name != ".." else { throw RemoteError.server("Il server ha inviato un nome non valido.") }
        let dst = FileOps.uniqueURL(folder.appendingPathComponent(name))
        guard entry.isDirectory else {
            progress.update(progress.fraction, name)
            do { try await download(entry, to: dst, progress: progress) } catch {
                try? FileManager.default.removeItem(at: dst)
                throw error
            }
            if let m = entry.modified { try? FileManager.default.setAttributes([.modificationDate: m], ofItemAtPath: dst.path) }
            return dst
        }
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        let children = try await list(entry.path)
        for (i, c) in children.enumerated() where !(c.isDirectory && c.isSymlink) {
            let n = Double(children.count)
            _ = try await downloadTree(c, into: dst, progress: progress.portion(Double(i) / n, Double(i + 1) / n))
        }
        return dst
    }

    /// Carica un file o una cartella intera dentro `dir`, unendola a quella già presente.
    func uploadTree(_ url: URL, into dir: String, progress: ArchiveProgress) async throws {
        try progress.check()
        let target = RemotePath.join(dir, url.lastPathComponent)
        progress.update(progress.fraction, url.lastPathComponent)
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        guard isDir else { return try await upload(url, to: target, progress: progress) }
        let present = try await list(dir).contains { $0.name == url.lastPathComponent && $0.isDirectory }
        if !present { try await makeDirectory(target) }
        let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .filter { !ArchiveCreator.isSystemJunk($0.lastPathComponent) }
        for (i, c) in children.enumerated() {
            let n = Double(children.count)
            try await uploadTree(c, into: target, progress: progress.portion(Double(i) / n, Double(i + 1) / n))
        }
    }

    func removeTree(_ entry: RemoteEntry, progress: ArchiveProgress) async throws {
        try progress.check()
        progress.update(progress.fraction, entry.name)
        // di un collegamento si elimina il collegamento, mai il contenuto a cui porta
        if entry.isDirectory && !entry.isSymlink {
            for c in try await list(entry.path) { try await removeTree(c, progress: progress) }
        }
        try await remove(entry)
    }
}

/// Fa eseguire le operazioni una alla volta sulla stessa connessione.
actor AsyncMutex {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func unlock() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}

/// Verifica dei certificati e credenziali per le connessioni URLSession.
final class RemoteSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    let host: String
    let allowsUntrusted: Bool
    let credential: URLCredential?
    /// Chiamata quando il certificato del server non è riconosciuto e l'utente non l'ha accettato.
    var onUntrusted: (() -> Void)?

    init(host: String, allowsUntrusted: Bool, credential: URLCredential? = nil) {
        self.host = host
        self.allowsUntrusted = allowsUntrusted
        self.credential = credential
    }

    private func answer(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            if allowsUntrusted, let trust = space.serverTrust { return (.useCredential, URLCredential(trust: trust)) }
            if let onUntrusted, let trust = space.serverTrust, !SecTrustEvaluateWithError(trust, nil) { onUntrusted() }
            return (.performDefaultHandling, nil)
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM:
            // mai inviare la password a un host diverso da quello scelto (per esempio dopo un reindirizzamento)
            guard challenge.previousFailureCount == 0, let credential, space.host.caseInsensitiveCompare(host) == .orderedSame else {
                return (.performDefaultHandling, nil)
            }
            return (.useCredential, credential)
        default: return (.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let a = answer(challenge)
        completionHandler(a.0, a.1)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let a = answer(challenge)
        completionHandler(a.0, a.1)
    }
}
