import Foundation
import Network
import Observation

/// Server Wi-Fi dell'app: pagina per il browser e disco WebDAV, con password e sola lettura facoltative.
@MainActor
@Observable
final class WebServer {
    static let shared = WebServer()

    private(set) var isRunning = false
    private(set) var address: String?
    private(set) var log: [String] = []
    /// Cresce quando qualcuno modifica la libreria dalla rete.
    private(set) var changes = 0
    var error: String?

    var port: Int = UserDefaults.standard.object(forKey: "webPort") as? Int ?? 8080 { didSet { UserDefaults.standard.set(port, forKey: "webPort") } }
    var user: String = UserDefaults.standard.string(forKey: "webUser") ?? "izeta" { didSet { UserDefaults.standard.set(user, forKey: "webUser") } }
    var password: String = SecretStore.load("webserver") ?? "" { didSet { SecretStore.save(password, "webserver") } }
    var readOnly: Bool = UserDefaults.standard.bool(forKey: "webReadOnly") { didSet { UserDefaults.standard.set(readOnly, forKey: "webReadOnly") } }

    @ObservationIgnored private var server: HTTPFileServer?

    func start() {
        error = nil
        guard (1024...65535).contains(port) else { error = "La porta deve essere tra 1024 e 65535."; return }
        var c = HTTPFileServer.Configuration(root: Workspace.documents)
        c.port = UInt16(port)
        c.user = user
        c.password = password
        c.readOnly = readOnly
        c.trash = { try FileOps.moveToTrash($0) }
        let s = HTTPFileServer(c)
        s.onEvent = { [weak self] text, changed in
            Task { @MainActor in self?.note(text, changed) }
        }
        s.onState = { [weak self, weak s] failure in
            Task { @MainActor in
                guard let self, let s, self.server === s else { return }
                if let failure {
                    self.stop()
                    self.error = "Server non avviato: \(failure)"
                } else {
                    self.isRunning = true
                    self.address = Self.wifiAddress().map { "http://\($0):\(self.port)" }
                }
            }
        }
        server = s
        do { try s.start() } catch {
            server = nil
            self.error = error.localizedDescription
        }
    }

    func stop() {
        server?.stop()
        server = nil
        isRunning = false
    }

    private func note(_ text: String, _ changed: Bool) {
        log.append("\(Date().formatted(date: .omitted, time: .shortened))  \(text)")
        if log.count > 100 { log.removeFirst() }
        if changed { changes += 1 }
    }

    nonisolated static func wifiAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var fallback: String?
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if name == "en0" { return ip }
            if name.hasPrefix("en") || name.hasPrefix("bridge"), !ip.hasPrefix("169.254") { fallback = ip }
        }
        return fallback
    }
}
