import Foundation
import Observation
import Security

/// Password e chiavi private nel portachiavi del dispositivo.
enum SecretStore {
    private static let service = "com.iamgasgass.izeta.servers"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// Un valore vuoto elimina la voce.
    static func save(_ value: String, _ account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query(account)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

/// Server salvati dall'utente.
@MainActor
@Observable
final class ServerStore {
    static let shared = ServerStore()

    private(set) var servers: [RemoteServer]
    private static let key = "remoteServers"

    private init() {
        servers = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([RemoteServer].self, from: $0) } ?? []
    }

    func save(_ s: RemoteServer) {
        if let i = servers.firstIndex(where: { $0.id == s.id }) { servers[i] = s } else { servers.append(s) }
        store()
    }

    func remove(_ s: RemoteServer) {
        servers.removeAll { $0.id == s.id }
        Self.setSecrets("", "", for: s)
        store()
    }

    func move(from: IndexSet, to: Int) {
        servers.move(fromOffsets: from, toOffset: to)
        store()
    }

    private func store() { UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: Self.key) }

    static func setSecrets(_ password: String, _ key: String, for s: RemoteServer) {
        SecretStore.save(password, "\(s.id.uuidString).password")
        SecretStore.save(key, "\(s.id.uuidString).key")
    }

    static func password(of s: RemoteServer) -> String { SecretStore.load("\(s.id.uuidString).password") ?? "" }
    static func privateKey(of s: RemoteServer) -> String { SecretStore.load("\(s.id.uuidString).key") ?? "" }

    static func fileSystem(for s: RemoteServer) throws -> RemoteFileSystem {
        let password = password(of: s)
        switch s.kind {
        case .smb: return SMBFileSystem(server: s, password: password)
        case .sftp: return SFTPFileSystem(server: s, secret: password, privateKey: privateKey(of: s))
        case .ftp, .ftps: return FTPClient(server: s, password: password)
        case .webdav, .webdavs: return try WebDAVClient(server: s, password: password)
        }
    }
}

/// Collegamento aperto con un server, condiviso dalle cartelle che si visitano.
@MainActor
@Observable
final class RemoteSession {
    private(set) var server: RemoteServer
    private(set) var root: String?
    var failure: String?
    /// Impronta della chiave SSH da confermare.
    var pendingKey: (fingerprint: String, known: Bool)?
    @ObservationIgnored private(set) var files: RemoteFileSystem?

    init(_ server: RemoteServer) { self.server = server }

    deinit {
        if let files { Task.detached { await files.disconnect() } }
    }

    func connect() async {
        failure = nil
        do {
            let fs = try ServerStore.fileSystem(for: server)
            try await fs.connect()
            files = fs
            if server.path.isEmpty, let ssh = fs as? SFTPFileSystem {
                root = (try? await ssh.home()) ?? "/"
            } else {
                root = RemotePath.normalize(server.path)
            }
        } catch RemoteError.untrustedHostKey(let fingerprint, let known) {
            pendingKey = (fingerprint, known)
        } catch { failure = error.localizedDescription }
    }

    func trustPendingKey() async {
        guard let k = pendingKey else { return }
        pendingKey = nil
        server.hostKey = k.fingerprint
        ServerStore.shared.save(server)
        await connect()
    }
}
