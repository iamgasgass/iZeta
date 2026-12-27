import SwiftUI
import Observation

/// Schede aperte della libreria, ognuna con la propria posizione.
@MainActor
@Observable
final class BrowserTabs {
    struct Tab: Identifiable {
        let id = UUID()
        var path = NavigationPath()
        /// Ultima cartella mostrata, per il titolo nell'elenco delle schede.
        var location = Workspace.documents
    }

    private(set) var tabs: [Tab]
    private(set) var currentID: UUID

    init() {
        let t = Tab()
        tabs = [t]
        currentID = t.id
    }

    /// Percorso della scheda corrente. L'associazione resta legata alla sua scheda anche durante il cambio.
    var pathBinding: Binding<NavigationPath> {
        let id = currentID
        return Binding(get: { self.tabs.first { $0.id == id }?.path ?? NavigationPath() },
                       set: { new in if let i = self.tabs.firstIndex(where: { $0.id == id }) { self.tabs[i].path = new } })
    }

    func select(_ id: UUID) { if tabs.contains(where: { $0.id == id }) { currentID = id } }

    func newTab(at url: URL = Workspace.documents) {
        var t = Tab()
        t.path = Self.path(to: url)
        t.location = url
        tabs.append(t)
        currentID = t.id
    }

    func close(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: i)
        if tabs.isEmpty { newTab() } else if currentID == id { currentID = tabs[min(i, tabs.count - 1)].id }
    }

    func closeOthers() { tabs.removeAll { $0.id != currentID } }

    /// Porta la scheda corrente su un file o una cartella.
    func open(_ url: URL) {
        guard let i = tabs.firstIndex(where: { $0.id == currentID }) else { return }
        tabs[i].path = Self.path(to: url)
    }

    func note(_ folder: URL) {
        guard let i = tabs.firstIndex(where: { $0.id == currentID }), tabs[i].location != folder else { return }
        tabs[i].location = folder
    }

    /// Tutte le cartelle intermedie, così "indietro" risale di un livello alla volta.
    private static func path(to url: URL) -> NavigationPath {
        var path = NavigationPath()
        let rel = Workspace.relativePath(url)
        if rel.isEmpty { return path }
        if !rel.hasPrefix("/") {
            var cur = Workspace.documents
            for comp in rel.split(separator: "/").dropLast() {
                cur = cur.appendingPathComponent(String(comp), isDirectory: true)
                path.append(cur)
            }
        } else if let root = ExternalFolders.shared.root(containing: url), !FileOps.sameLocation(root, url) {
            path.append(root)
            var cur = root
            let inner = CanonicalPath.relative(url, to: root) ?? ""
            for comp in inner.split(separator: "/").dropLast() {
                cur = cur.appendingPathComponent(String(comp), isDirectory: true)
                path.append(cur)
            }
        }
        path.append(url)
        return path
    }
}

/// Link diretti ai file della libreria: izeta://view/Cartella/file.txt
enum IzetaLink {
    static let scheme = "izeta"

    static func make(for url: URL) -> URL? {
        let rel = Workspace.relativePath(url)
        guard !rel.isEmpty, !rel.hasPrefix("/") else { return nil }
        var c = URLComponents()
        c.scheme = scheme
        c.host = "view"
        c.path = "/" + rel
        return c.url
    }

    /// Il link può venire da qualsiasi app: porta solo a elementi dentro la libreria.
    static func resolve(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == scheme, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let target = Workspace.documents.appendingPathComponent(c.host == "view" ? c.path : "")
        return FileOps.isInside(target, Workspace.documents, orSame: true) ? target : Workspace.documents
    }
}

/// Cartelle dell'app File (iCloud Drive, NAS, altre app) aperte direttamente, senza copiarle.
@MainActor
@Observable
final class ExternalFolders {
    static let shared = ExternalFolders()

    struct Folder: Identifiable {
        let id: Data
        let name: String
        /// Nil se la cartella al momento non è raggiungibile.
        let url: URL?
    }

    private(set) var folders: [Folder] = []
    private static let key = "externalFolders"

    private init() {
        var saved = UserDefaults.standard.array(forKey: Self.key) as? [[String: Any]] ?? []
        for (i, d) in saved.enumerated() {
            guard let data = d["bookmark"] as? Data else { continue }
            var stale = false
            let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
            let ok = url?.startAccessingSecurityScopedResource() ?? false
            var id = data
            if stale, ok, let new = try? url?.bookmarkData() {
                id = new
                saved[i]["bookmark"] = new
            }
            folders.append(Folder(id: id, name: url?.lastPathComponent ?? d["name"] as? String ?? "Cartella", url: ok ? url : nil))
        }
        save()
    }

    func add(_ url: URL) throws {
        if folders.contains(where: { $0.url.map { FileOps.sameLocation($0, url) } ?? false }) { return }
        // l'accesso resta aperto per tutta la durata dell'app
        guard url.startAccessingSecurityScopedResource() else { throw ArchiveError.io("iOS non permette di aprire questa cartella.") }
        let data = try url.bookmarkData()
        folders.append(Folder(id: data, name: url.lastPathComponent, url: url))
        save()
    }

    func remove(_ f: Folder) {
        f.url?.stopAccessingSecurityScopedResource()
        folders.removeAll { $0.id == f.id }
        save()
    }

    func move(from: IndexSet, to: Int) {
        folders.move(fromOffsets: from, toOffset: to)
        save()
    }

    func root(containing url: URL) -> URL? { folders.compactMap(\.url).first { FileOps.isInside(url, $0, orSame: true) } }

    private func save() {
        UserDefaults.standard.set(folders.map { ["bookmark": $0.id, "name": $0.name] as [String: Any] }, forKey: Self.key)
    }
}

extension Workspace {
    /// Vero se il file appartiene all'utente (libreria o cartella esterna) e si può modificare sul posto.
    @MainActor
    static func isEditable(_ url: URL) -> Bool {
        FileOps.isInside(url, documents) || ExternalFolders.shared.root(containing: url) != nil
    }
}

/// Pulsanti disponibili per la barra dei comandi.
enum BarAction: String, CaseIterable, Identifiable {
    case tabs, clipboard, create, search, select, layout, hidden, home, favorites, usage

    static let standard: [BarAction] = [.tabs, .clipboard, .create, .search, .select]
    var id: String { rawValue }
    var label: String {
        switch self {
        case .tabs: return "Schede"
        case .clipboard: return "Appunti"
        case .create: return "Nuovo"
        case .search: return "Cerca"
        case .select: return "Seleziona"
        case .layout: return "Vista"
        case .hidden: return "Nascosti"
        case .home: return "Inizio"
        case .favorites: return "Preferiti"
        case .usage: return "Spazio"
        }
    }
    var symbol: String {
        switch self {
        case .tabs: return "square.on.square"
        case .clipboard: return "doc.on.clipboard"
        case .create: return "plus"
        case .search: return "magnifyingglass"
        case .select: return "checkmark.circle"
        case .layout: return "square.grid.2x2"
        case .hidden: return "eye"
        case .home: return "house"
        case .favorites: return "star"
        case .usage: return "chart.pie"
        }
    }
}
