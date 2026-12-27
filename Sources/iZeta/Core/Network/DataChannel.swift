import Foundation
import Network
import Security

/// Risposta attesa una sola volta, anche se arrivano più eventi (dati, errore, tempo scaduto).
final class ReplyOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Error>?
    private var timer: DispatchWorkItem?

    init(_ c: CheckedContinuation<T, Error>) { cont = c }

    func arm(_ t: DispatchWorkItem) { lock.withLock { timer = t } }

    func finish(_ r: Result<T, Error>) {
        let (c, t) = lock.withLock { () -> (CheckedContinuation<T, Error>?, DispatchWorkItem?) in
            defer { cont = nil; timer = nil }
            return (cont, timer)
        }
        t?.cancel()
        c?.resume(with: r)
    }
}

/// Connessione per i dati di FTP. A differenza di URLSessionStreamTask segnala la fine dei dati anche con TLS.
final class DataChannel {
    private let connection: NWConnection
    private let secure: Bool
    private let queue = DispatchQueue(label: "izeta.ftp.data")

    init(host: String, port: Int, secure: Bool, allowsUntrusted: Bool) throws {
        self.secure = secure
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else { throw RemoteError.server("Porta dei dati non valida.") }
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 20
        tcp.noDelay = true
        var tls: NWProtocolTLS.Options?
        if secure {
            let o = NWProtocolTLS.Options()
            sec_protocol_options_set_min_tls_protocol_version(o.securityProtocolOptions, .TLSv12)
            if allowsUntrusted {
                // scelta esplicita dell'utente per il proprio server
                sec_protocol_options_set_verify_block(o.securityProtocolOptions, { _, _, done in done(true) }, queue)
            }
            tls = o
        }
        connection = NWConnection(host: NWEndpoint.Host(host), port: p, using: NWParameters(tls: tls, tcp: tcp))
    }

    /// Esegue un'operazione; se il server resta muto troppo a lungo chiude la connessione.
    private func waiting<T>(_ seconds: Double, _ body: @escaping (ReplyOnce<T>) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            let once = ReplyOnce(cont)
            let timer = DispatchWorkItem { [connection] in
                once.finish(.failure(RemoteError.server("Il server non risponde sul canale dei dati.")))
                connection.cancel()
            }
            once.arm(timer)
            queue.asyncAfter(deadline: .now() + seconds, execute: timer)
            body(once)
        }
    }

    private static func translate(_ e: NWError) -> Error {
        if case .tls = e { return RemoteError.server("Canale dei dati cifrato non riuscito: controlla il certificato del server, oppure il server richiede di riusare la sessione TLS.") }
        return RemoteError.server("Canale dei dati non raggiungibile (\(e.localizedDescription)).")
    }

    private let stateLock = NSLock()
    private var outcome: Result<Void, Error>?
    private var waiter: ReplyOnce<Void>?

    /// Avvia la connessione senza aspettarla: con TLS il server risponde solo dopo aver ricevuto il comando.
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.settle(.success(()))
            case .failed(let e), .waiting(let e): self?.settle(.failure(Self.translate(e)))
            case .cancelled: self?.settle(.failure(RemoteError.notConnected))
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func settle(_ r: Result<Void, Error>) {
        let w = stateLock.withLock { () -> ReplyOnce<Void>? in
            if outcome == nil { outcome = r }
            defer { waiter = nil }
            return waiter
        }
        w?.finish(r)
    }

    func ready() async throws {
        try await waiting(30) { once in
            let done = self.stateLock.withLock { () -> Result<Void, Error>? in
                if self.outcome == nil { self.waiter = once }
                return self.outcome
            }
            if let done { once.finish(done) }
        }
    }

    func read(max: Int) async throws -> (Data, eof: Bool) {
        try await waiting(60) { once in
            self.connection.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, complete, error in
                if let data, !data.isEmpty { return once.finish(.success((data, complete))) }
                // molti server chiudono senza il saluto TLS: la completezza si verifica con la risposta di controllo
                if case .tls(let s)? = error, s == errSSLClosedNoNotify || s == errSSLClosedGraceful { return once.finish(.success((Data(), true))) }
                if let error { return once.finish(.failure(Self.translate(error))) }
                once.finish(.success((Data(), complete)))
            }
        }
    }

    func write(_ d: Data) async throws {
        try await waiting(120) { (once: ReplyOnce<Void>) in
            self.connection.send(content: d, completion: .contentProcessed { e in once.finish(e.map { .failure(Self.translate($0)) } ?? .success(())) })
        }
    }

    /// Fine dei dati. Con TLS il saluto di chiusura parte solo chiudendo la connessione (che consegna prima
    /// i dati in attesa): con la sola fine della scrittura molti server restano ad aspettare.
    func finish() async throws {
        if secure { connection.cancel(); return }
        try await waiting(60) { (once: ReplyOnce<Void>) in
            self.connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                                 completion: .contentProcessed { e in once.finish(e.map { .failure(Self.translate($0)) } ?? .success(())) })
        }
    }

    func cancel() { connection.cancel() }
}
