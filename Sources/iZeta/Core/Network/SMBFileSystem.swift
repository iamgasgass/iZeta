import Foundation
import SMBClient

/// Condivisioni Windows, NAS e Mac (SMB 2 e 3). Il primo livello del percorso è il nome della condivisione.
final class SMBFileSystem: RemoteFileSystem {
    private let server: RemoteServer
    private let password: String
    private let mutex = AsyncMutex()
    private var client: SMBClient?
    private var share: String?
    private let activity = Activity()
    /// Secondi di silenzio dopo cui la connessione si considera persa (la libreria non ha un tempo massimo).
    private let silence: TimeInterval = 40

    private final class Activity: @unchecked Sendable {
        private let lock = NSLock()
        private var last = Date()
        private var expired = false
        func begin() { lock.withLock { last = Date(); expired = false } }
        func touch() { lock.withLock { last = Date() } }
        var didExpire: Bool { lock.withLock { expired } }
        func expire(after s: TimeInterval) -> Bool {
            lock.withLock {
                if Date().timeIntervalSince(last) > s { expired = true }
                return expired
            }
        }
    }

    /// Chiude la connessione se non arriva più nulla: così la richiesta in attesa termina con un errore.
    private func watching<T>(_ c: SMBClient, _ body: () async throws -> T) async throws -> T {
        activity.begin()
        let activity = activity, silence = silence
        let session = c.session
        let watchdog = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled, activity.expire(after: silence) { session.disconnect(); return }
            }
        }
        defer { watchdog.cancel() }
        return try await body()
    }

    init(server: RemoteServer, password: String) {
        self.server = server
        self.password = password
    }

    /// Operazioni una alla volta; se la connessione è caduta la prossima operazione la riapre.
    private func run<T>(_ body: (SMBClient) async throws -> T) async throws -> T {
        await mutex.lock()
        do {
            let c: SMBClient
            if let client { c = client } else { c = try await open() }
            let r = try await watching(c) { try await body(c) }
            await mutex.unlock()
            return r
        } catch {
            if activity.didExpire {
                drop()
                await mutex.unlock()
                throw RemoteError.server("Il server ha smesso di rispondere.")
            }
            if !(error is ErrorResponse), !(error is RemoteError), !(error is ArchiveError), !(error is CocoaError) { drop() }
            if let e = error as? ErrorResponse, [.networkNameDeleted, .userSessionDeleted, .networkSessionExpired].contains(where: { NTStatus(e.header.status) == $0 }) { drop() }
            await mutex.unlock()
            throw Self.translate(error)
        }
    }

    private func drop() {
        client?.session.disconnect()
        client = nil
        share = nil
    }

    private func open() async throws -> SMBClient {
        let c = SMBClient(host: server.host, port: server.effectivePort)
        // "DOMINIO\utente" come in Windows
        let parts = server.user.split(separator: "\\", maxSplits: 1).map(String.init)
        let user = parts.last ?? "", domain = parts.count == 2 ? parts[0] : nil
        // la libreria non ha un tempo massimo: senza, un indirizzo sbagliato aspetterebbe a lungo
        let guardTask = Task {
            try await Task.sleep(nanoseconds: 20_000_000_000)
            c.session.disconnect()
        }
        defer { guardTask.cancel() }
        do {
            try await c.login(username: user.isEmpty ? nil : user, password: user.isEmpty ? nil : password, domain: domain)
        } catch {
            c.session.disconnect()
            throw error
        }
        client = c
        return c
    }

    private static func translate(_ error: Error) -> Error {
        if let e = error as? ErrorResponse {
            let s = NTStatus(e.header.status)
            func `is`(_ codes: ErrorCode...) -> Bool { codes.contains { s == $0 } }
            if `is`(.logonFailure) { return RemoteError.authentication }
            if `is`(.accessDenied) { return RemoteError.server("Il server non permette questa operazione.") }
            if `is`(.objectNameNotFound, .objectPathNotFound, .noSuchFile) { return RemoteError.server("Elemento non trovato sul server.") }
            if `is`(.badNetworkName) { return RemoteError.server("Condivisione non trovata sul server.") }
            if `is`(.objectNameCollision) { return RemoteError.server("Esiste già un elemento con questo nome.") }
            if `is`(.sharingViolation) { return RemoteError.server("Il file è in uso da un altro programma.") }
            if `is`(.directoryNotEmpty) { return RemoteError.server("La cartella non è vuota.") }
            if `is`(.objectNameInvalid) { return RemoteError.server("Il nome contiene caratteri che il server non accetta.") }
            if `is`(.networkNameDeleted, .userSessionDeleted, .networkSessionExpired) { return RemoteError.notConnected }
            return RemoteError.server("Errore del server SMB: \(s.description)")
        }
        return error is ConnectionError ? RemoteError.notConnected : error
    }

    /// Divide "/Condivisione/cartella/file" e apre la condivisione, se non è già quella in uso.
    private func enter(_ path: String, _ c: SMBClient) async throws -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.first else { throw RemoteError.server("Scegli prima una condivisione.") }
        if share != name {
            if share != nil { _ = try? await c.disconnectShare() }
            share = nil
            _ = try await c.connectShare(name)
            share = name
        }
        // SMB vuole nomi in forma composta e "\" come separatore
        return parts.dropFirst().joined(separator: "\\").precomposedStringWithCanonicalMapping
    }

    private func enterItem(_ path: String, _ c: SMBClient) async throws -> String {
        let p = try await enter(path, c)
        guard !p.isEmpty else { throw RemoteError.server("Le condivisioni si gestiscono dal server.") }
        return p
    }

    func connect() async throws { try await run { _ in } }

    func disconnect() async {
        await mutex.lock()
        if let client {
            // l'addio è una cortesia: se il server non risponde si chiude comunque
            let t = Task { _ = try? await client.logoff() }
            let limit = Task { try? await Task.sleep(nanoseconds: 2_000_000_000); client.session.disconnect() }
            await t.value
            limit.cancel()
        }
        drop()
        await mutex.unlock()
    }

    func list(_ path: String) async throws -> [RemoteEntry] {
        try await run { c in
            if path.split(separator: "/").isEmpty {
                return try await c.listShares()
                    .filter { $0.type.rawValue & 0x0FFF_FFFF == 0 && !$0.name.hasSuffix("$") }
                    .map { RemoteEntry(path: "/" + $0.name, isDirectory: true) }
            }
            let p = try await self.enter(path, c)
            return try await c.listDirectory(path: p).filter { $0.name != "." && $0.name != ".." }.map {
                var e = RemoteEntry(path: RemotePath.join(path, $0.name), isDirectory: $0.isDirectory)
                e.size = Int64(clamping: $0.size)
                e.modified = $0.lastWriteTime
                return e
            }
        }
    }

    func download(_ entry: RemoteEntry, to url: URL, progress: ArchiveProgress) async throws {
        try await run { c in
            let p = try await self.enterItem(entry.path, c)
            let reader = c.fileReader(path: p)
            do {
                let size = try await reader.fileSize
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw ArchiveError.io("Impossibile creare «\(url.lastPathComponent)».") }
                let out = try FileHandle(forWritingTo: url)
                defer { try? out.close() }
                var at: UInt64 = 0
                while at < size {
                    try progress.check()
                    let d = try await reader.read(offset: at, length: UInt32(min(1 << 20, size - at)))
                    if d.isEmpty { throw RemoteError.server("Il file si è interrotto prima della fine.") }
                    try out.write(contentsOf: d)
                    at += UInt64(d.count)
                    activity.touch()
                    progress.update(Double(at) / Double(size))
                }
            } catch {
                try? await reader.close()
                throw error
            }
            try await reader.close()
        }
    }

    func upload(_ url: URL, to path: String, progress: ArchiveProgress) async throws {
        try await run { c in
            let p = try await self.enterItem(path, c)
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            let size = Double((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            let f = try await c.session.create(desiredAccess: [.readData, .writeData, .appendData, .readAttributes, .writeAttributes], fileAttributes: [.archive],
                                               shareAccess: [.read], createDisposition: .overwriteIf, createOptions: [], name: p)
            let piece = Int(max(4096, min(c.session.maxWriteSize, 1 << 20)))
            do {
                var at: UInt64 = 0
                while true {
                    try progress.check()
                    guard let d = try input.read(upToCount: piece), !d.isEmpty else { break }
                    try await c.session.write(data: d, fileId: f.fileId, offset: at)
                    at += UInt64(d.count)
                    activity.touch()
                    if size > 0 { progress.update(Double(at) / size) }
                }
            } catch {
                _ = try? await c.session.close(fileId: f.fileId)
                // meglio nessun file che uno a metà
                try? await c.deleteFile(path: p)
                throw error
            }
            try await c.session.close(fileId: f.fileId)
        }
    }

    func makeDirectory(_ path: String) async throws {
        try await run { c in try await c.createDirectory(path: try await self.enterItem(path, c)) }
    }

    func remove(_ entry: RemoteEntry) async throws {
        try await run { c in
            let p = try await self.enterItem(entry.path, c)
            if entry.isDirectory { try await c.deleteDirectory(path: p) } else { try await c.deleteFile(path: p) }
        }
    }

    func rename(_ path: String, to newPath: String) async throws {
        try await run { c in
            let a = try await self.enterItem(path, c)
            guard newPath.split(separator: "/").first == path.split(separator: "/").first else {
                throw RemoteError.server("Non si può spostare direttamente tra condivisioni diverse.")
            }
            try await c.move(from: a, to: try await self.enterItem(newPath, c))
        }
    }
}
