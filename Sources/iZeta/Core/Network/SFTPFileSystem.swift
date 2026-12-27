import Foundation
import CryptoKit
import NIOCore
import NIOSSH
import Citadel

/// File di un server SSH.
final class SFTPFileSystem: RemoteFileSystem {
    private let server: RemoteServer
    /// Password, oppure frase che protegge la chiave privata.
    private let secret: String
    private let privateKey: String?
    private let mutex = AsyncMutex()
    private var ssh: SSHClient?
    private var sftp: SFTPClient?
    private var listings = 0

    init(server: RemoteServer, secret: String, privateKey: String?) {
        self.server = server
        self.secret = secret
        self.privateKey = server.usesPrivateKey ? privateKey : nil
    }

    /// Al primo collegamento la chiave del server va confermata; poi deve restare la stessa.
    private final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
        let expected: String?
        private let lock = NSLock()
        private var refused: RemoteError?
        var error: RemoteError? { lock.withLock { refused } }

        init(expected: String?) { self.expected = expected }

        func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
            // stesso formato mostrato da ssh: SHA256 della chiave, in Base64 senza "="
            let text = String(openSSHPublicKey: hostKey).split(separator: " ")
            let blob = text.count > 1 ? Data(base64Encoded: String(text[1])) ?? Data() : Data()
            let print = "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
            if !blob.isEmpty, print == expected { return validationCompletePromise.succeed(()) }
            let e = RemoteError.untrustedHostKey(fingerprint: print, known: expected != nil)
            lock.withLock { refused = e }
            validationCompletePromise.fail(e)
        }
    }

    private func method() throws -> SSHAuthenticationMethod {
        let user = server.user
        guard let privateKey else { return .passwordBased(username: user, password: secret) }
        let phrase = secret.isEmpty ? nil : Data(secret.utf8)
        let text = privateKey.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        guard text.contains("BEGIN OPENSSH PRIVATE KEY") else {
            throw RemoteError.server("La chiave deve essere nel formato OpenSSH («BEGIN OPENSSH PRIVATE KEY»). Una chiave PEM si converte con: ssh-keygen -p -f chiave")
        }
        if let k = try? Curve25519.Signing.PrivateKey(sshEd25519: text, decryptionKey: phrase) { return .ed25519(username: user, privateKey: k) }
        if let k = try? Insecure.RSA.PrivateKey(sshRsa: text, decryptionKey: phrase) { return .rsa(username: user, privateKey: k) }
        throw RemoteError.server("Chiave privata non leggibile: controlla la frase di protezione. Sono supportate le chiavi Ed25519 e RSA.")
    }

    private func open() async throws -> SFTPClient {
        if let sftp, sftp.isActive, ssh?.isConnected == true {
            // la libreria non chiude le cartelle elencate: ogni tanto si riapre il canale perché il server non esaurisca le risorse
            if listings < 100 { return sftp }
            try? await sftp.close()
            listings = 0
            if let ssh, let fresh = try? await ssh.openSFTP() { self.sftp = fresh; return fresh }
        }
        await drop()
        let check = HostKeyCheck(expected: server.hostKey)
        _ = try method()   // segnala subito una chiave privata non valida
        let make = { [self] in (try? method()) ?? .passwordBased(username: server.user, password: "") }
        var s = SSHClientSettings(host: server.host, port: server.effectivePort, authenticationMethod: make, hostKeyValidator: .custom(check))
        s.algorithms = .all
        s.connectTimeout = .seconds(20)
        do {
            let c = try await SSHClient.connect(to: s)
            ssh = c
            let f = try await c.openSFTP()
            sftp = f
            listings = 0
            return f
        } catch {
            await drop()
            throw check.error ?? error
        }
    }

    private func drop() async {
        try? await ssh?.close()
        ssh = nil
        sftp = nil
    }

    private func run<T>(_ body: (SFTPClient) async throws -> T) async throws -> T {
        await mutex.lock()
        do {
            let r = try await body(try await open())
            await mutex.unlock()
            return r
        } catch {
            await mutex.unlock()
            throw Self.translate(error)
        }
    }

    private static func translate(_ error: Error) -> Error {
        func status(_ s: SFTPMessage.Status) -> RemoteError {
            switch s.errorCode {
            case .noSuchFile: return .server("Elemento non trovato sul server.")
            case .permissionDenied: return .server("Il server non permette questa operazione.")
            case .noConnection, .connectionLost: return .notConnected
            default: return .server(s.message.isEmpty || s.message == "Failure" ? "Il server non ha potuto completare l'operazione." : s.message)
            }
        }
        switch error {
        case let s as SFTPMessage.Status: return status(s)
        case SFTPError.errorStatus(let s): return status(s)
        case SFTPError.connectionClosed, SFTPError.missingResponse: return RemoteError.notConnected
        case SSHClientError.allAuthenticationOptionsFailed, SSHClientError.unsupportedPasswordAuthentication, SSHClientError.unsupportedPrivateKeyAuthentication:
            return RemoteError.authentication
        case is RemoteError, is ArchiveError, is CocoaError, is CancellationError: return error
        case is SFTPError, is ChannelError: return RemoteError.server("Collegamento SSH non riuscito (\(error)).")
        default:
            // gli errori di rete di SwiftNIO hanno solo una descrizione tecnica
            return RemoteError.server("Collegamento al server non riuscito. (\(String(describing: error).prefix(160)))")
        }
    }

    func connect() async throws { try await run { _ in } }

    func disconnect() async {
        await mutex.lock()
        await drop()
        await mutex.unlock()
    }

    /// Cartella personale dell'utente sul server.
    func home() async throws -> String { try await run { try await $0.getRealPath(atPath: ".") } }

    func list(_ path: String) async throws -> [RemoteEntry] {
        try await run { c in
            listings += 1
            var out: [RemoteEntry] = []
            for item in try await c.listDirectory(atPath: path).flatMap(\.components) where item.filename != "." && item.filename != ".." {
                var a = item.attributes
                let full = RemotePath.join(path, item.filename)
                let type = (a.permissions ?? 0) & 0o170000
                let link = type == 0o120000
                // di un collegamento interessa l'elemento a cui porta
                if link, let real = try? await c.getAttributes(at: full) { a = real }
                var e = RemoteEntry(path: full, isDirectory: (a.permissions ?? 0) & 0o170000 == 0o040000 || (type == 0 && item.longname.hasPrefix("d")))
                e.size = e.isDirectory ? 0 : Int64(clamping: a.size ?? 0)
                e.modified = a.accessModificationTime?.modificationTime
                e.permissions = a.permissions.map { UInt16($0 & 0o7777) }
                e.isSymlink = link
                out.append(e)
            }
            return out
        }
    }

    /// Richieste contemporanee: con una alla volta la velocità dipenderebbe dalla latenza.
    private static let window = 16
    private static let piece = 32_000

    func download(_ entry: RemoteEntry, to url: URL, progress: ArchiveProgress) async throws {
        try await run { c in
            let f = try await c.openFile(filePath: entry.path, flags: .read)
            do {
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw ArchiveError.io("Impossibile creare «\(url.lastPathComponent)».") }
                let out = try FileHandle(forWritingTo: url)
                defer { try? out.close() }
                let size = Int64(clamping: try await f.readAttributes().size ?? 0)
                var at: Int64 = 0
                while at < size {
                    try progress.check()
                    let offsets = (0..<Self.window).map { at + Int64($0 * Self.piece) }.filter { $0 < size }
                    let parts = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                        for (i, o) in offsets.enumerated() {
                            let want = Int(min(Int64(Self.piece), size - o))
                            group.addTask { (i, try await Self.read(f, at: UInt64(o), count: want)) }
                        }
                        var r = [Data](repeating: Data(), count: offsets.count)
                        for try await (i, d) in group { r[i] = d }
                        return r
                    }
                    for p in parts { try out.write(contentsOf: p); at += Int64(p.count) }
                    progress.update(Double(at) / Double(size))
                }
                // alcuni file di sistema dichiarano zero byte ma hanno un contenuto
                if size == 0 {
                    while true {
                        try progress.check()
                        let d = try await f.read(from: UInt64(at), length: UInt32(Self.piece))
                        if d.readableBytes == 0 { break }
                        try out.write(contentsOf: Data(d.readableBytesView))
                        at += Int64(d.readableBytes)
                    }
                }
            } catch {
                try? await f.close()
                throw error
            }
            try await f.close()
        }
    }

    /// Il server può rispondere con meno byte di quelli chiesti: si insiste fino ad averli tutti.
    private static func read(_ f: SFTPFile, at offset: UInt64, count: Int) async throws -> Data {
        var d = Data()
        while d.count < count {
            let b = try await f.read(from: offset + UInt64(d.count), length: UInt32(count - d.count))
            if b.readableBytes == 0 { throw RemoteError.server("Il file si è interrotto prima della fine.") }
            d.append(contentsOf: b.readableBytesView)
        }
        return d
    }

    func upload(_ url: URL, to path: String, progress: ArchiveProgress) async throws {
        try await run { c in
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            let size = Double((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            let f = try await c.openFile(filePath: path, flags: [.write, .create, .truncate])
            do {
                var at: UInt64 = 0
                while true {
                    try progress.check()
                    guard let block = try input.read(upToCount: Self.window * Self.piece), !block.isEmpty else { break }
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        for start in stride(from: 0, to: block.count, by: Self.piece) {
                            let part = block.subdata(in: start..<min(start + Self.piece, block.count))
                            let o = at + UInt64(start)
                            group.addTask { try await f.write(ByteBuffer(bytes: part), at: o) }
                        }
                        try await group.waitForAll()
                    }
                    at += UInt64(block.count)
                    if size > 0 { progress.update(Double(at) / size) }
                }
            } catch {
                try? await f.close()
                try? await c.remove(at: path)
                throw error
            }
            try await f.close()
        }
    }

    func makeDirectory(_ path: String) async throws { try await run { try await $0.createDirectory(atPath: path) } }

    func remove(_ entry: RemoteEntry) async throws {
        try await run { c in
            if entry.isDirectory && !entry.isSymlink { try await c.rmdir(at: entry.path) } else { try await c.remove(at: entry.path) }
        }
    }

    func rename(_ path: String, to newPath: String) async throws { try await run { try await $0.rename(at: path, to: newPath) } }
}
