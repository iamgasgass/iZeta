import Foundation
import Observation

/// Scaricamenti da un indirizzo web, con pausa e ripresa. I file finiscono in "Download" nella libreria.
@MainActor
@Observable
final class DownloadCenter {
    static let shared = DownloadCenter()

    enum State: Equatable {
        case running, paused, done, failed(String)
    }

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var name: String
        var state = State.running
        var received: Int64 = 0
        /// Zero se il server non dichiara la dimensione.
        var total: Int64 = 0
        var file: URL?
        fileprivate var resume: Data?
        fileprivate var task: URLSessionDownloadTask?
    }

    private(set) var items: [Item] = []
    /// Cresce a ogni file completato.
    private(set) var completed = 0
    @ObservationIgnored private let handler = Handler()
    @ObservationIgnored private lazy var session = URLSession(configuration: .default, delegate: handler, delegateQueue: nil)

    nonisolated static var folder: URL { Workspace.documents.appendingPathComponent("Download", isDirectory: true) }

    private init() {
        handler.progress = { [weak self] task, received, total in
            Task { @MainActor in self?.update(task) { $0.received = received; $0.total = max(0, total) } }
        }
        handler.finished = { [weak self] task, result in
            Task { @MainActor in
                guard let self else { return }
                self.update(task) { i in
                    i.task = nil
                    switch result {
                    case .success(let u):
                        i.state = .done
                        i.file = u
                        i.name = u.lastPathComponent
                    case .failure(let e):
                        // una pausa arriva qui come annullamento: lo stato è già quello giusto
                        if i.state == .running {
                            i.state = .failed(e.localizedDescription)
                            i.resume = (e as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                        }
                    }
                }
                if case .success = result { self.completed += 1 }
            }
        }
    }

    /// Indirizzo scritto dall'utente: senza schema si usa https.
    static func url(from text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let u = URL(string: t.contains("://") ? t : "https://" + t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return nil }
        return u
    }

    func start(_ url: URL) {
        var item = Item(url: url, name: url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? url.host ?? "Download" : url.lastPathComponent)
        let t = session.downloadTask(with: url)
        item.task = t
        items.insert(item, at: 0)
        t.resume()
    }

    func pause(_ id: UUID) {
        guard let i = index(id), let t = items[i].task else { return }
        items[i].state = .paused
        t.cancel { data in
            Task { @MainActor in if let i = self.index(id) { self.items[i].resume = data } }
        }
    }

    func resume(_ id: UUID) {
        guard let i = index(id), items[i].state != .running, items[i].state != .done else { return }
        // senza dati di ripresa (server che non la prevede) si ricomincia da capo
        let t = items[i].resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: items[i].url)
        if items[i].resume == nil { items[i].received = 0 }
        items[i].resume = nil
        items[i].task = t
        items[i].state = .running
        t.resume()
    }

    /// Toglie dall'elenco; il file già scaricato resta nella libreria.
    func remove(_ id: UUID) {
        guard let i = index(id) else { return }
        items[i].task?.cancel()
        items.remove(at: i)
    }

    func clearFinished() { items.removeAll { $0.state == .done } }

    private func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    private func update(_ task: Int, _ body: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.task?.taskIdentifier == task }) else { return }
        body(&items[i])
    }

    private final class Handler: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        var progress: ((Int, Int64, Int64) -> Void)?
        var finished: ((Int, Result<URL, Error>) -> Void)?
        private let lock = NSLock()
        private var last: [Int: Date] = [:]

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            let id = downloadTask.taskIdentifier, now = Date()
            let due = lock.withLock { () -> Bool in
                if let l = last[id], now.timeIntervalSince(l) < 0.2, totalBytesWritten != totalBytesExpectedToWrite { return false }
                last[id] = now
                return true
            }
            if due { progress?(id, totalBytesWritten, totalBytesExpectedToWrite) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let id = downloadTask.taskIdentifier
            // il file provvisorio sparisce al termine di questo metodo: va spostato subito
            let result = Result { () -> URL in
                if let code = (downloadTask.response as? HTTPURLResponse)?.statusCode, !(200...299).contains(code) {
                    throw RemoteError.server("Il server ha risposto con l'errore \(code).")
                }
                let fm = FileManager.default
                try fm.createDirectory(at: DownloadCenter.folder, withIntermediateDirectories: true)
                var name = (downloadTask.response?.suggestedFilename ?? "Download").replacingOccurrences(of: "/", with: "-")
                if name.isEmpty || name == "." || name == ".." { name = "Download" }
                let dst = FileOps.uniqueURL(DownloadCenter.folder.appendingPathComponent(name))
                try fm.moveItem(at: location, to: dst)
                return dst
            }
            finished?(id, result)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.withLock { last[task.taskIdentifier] = nil }
            if let error { finished?(task.taskIdentifier, .failure(error)) }
        }
    }
}
