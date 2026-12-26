import SwiftUI
import Observation

/// Preferenze dell'app (UserDefaults).
@Observable
final class AppSettings {
    private let d = UserDefaults.standard

    var overwrite: ArchiveService.Overwrite {
        didSet { d.set(overwrite.rawValue, forKey: "overwrite") }
    }
    var extractIntoFolder: Bool { didSet { d.set(extractIntoFolder, forKey: "extractIntoFolder") } }
    var deleteArchiveAfterExtract: Bool { didSet { d.set(deleteArchiveAfterExtract, forKey: "deleteAfterExtract") } }
    var openFolderAfterExtract: Bool { didSet { d.set(openFolderAfterExtract, forKey: "openAfterExtract") } }
    var defaultFormat: CreateFormat { didSet { d.set(defaultFormat.rawValue, forKey: "defaultFormat") } }
    var defaultLevel: CompressionLevel { didSet { d.set(defaultLevel.rawValue, forKey: "compressionLevel") } }
    var storeOnly: Bool { didSet { d.set(storeOnly, forKey: "storeOnly") } }
    var defaultEncryption: ZipWriter.Encryption { didSet { d.set(defaultEncryption.rawValue, forKey: "encryption") } }
    var excludeSystemFiles: Bool { didSet { d.set(excludeSystemFiles, forKey: "excludeJunk") } }
    var showHiddenFiles: Bool { didSet { d.set(showHiddenFiles, forKey: "showHidden") } }
    var hideMacJunkInArchives: Bool { didSet { d.set(hideMacJunkInArchives, forKey: "hideJunkInArchives") } }
    var useTrash: Bool { didSet { d.set(useTrash, forKey: "useTrash") } }
    var biometricLock: Bool { didSet { d.set(biometricLock, forKey: "biometricLock") } }
    var rememberPasswords: Bool { didSet { d.set(rememberPasswords, forKey: "rememberPasswords") } }
    var sort: SortOrder { didSet { d.set(sort.rawValue, forKey: "sort") } }
    var sortAscending: Bool { didSet { d.set(sortAscending, forKey: "sortAscending") } }
    var foldersFirst: Bool { didSet { d.set(foldersFirst, forKey: "foldersFirst") } }
    var gridLayout: Bool { didSet { d.set(gridLayout, forKey: "gridLayout") } }

    enum SortOrder: String, CaseIterable, Identifiable {
        case name, date, size, kind
        var id: String { rawValue }
        var label: String {
            switch self {
            case .name: return "Nome"
            case .date: return "Data"
            case .size: return "Dimensione"
            case .kind: return "Tipo"
            }
        }
        var symbol: String {
            switch self {
            case .name: return "textformat"
            case .date: return "calendar"
            case .size: return "scalemass"
            case .kind: return "square.grid.2x2"
            }
        }
    }

    init() {
        d.register(defaults: ["extractIntoFolder": true, "excludeJunk": true, "hideJunkInArchives": true, "useTrash": true,
                              "sortAscending": true, "foldersFirst": true, "openAfterExtract": false])
        overwrite = ArchiveService.Overwrite(rawValue: d.string(forKey: "overwrite") ?? "") ?? .keepBoth
        extractIntoFolder = d.bool(forKey: "extractIntoFolder")
        deleteArchiveAfterExtract = d.bool(forKey: "deleteAfterExtract")
        openFolderAfterExtract = d.bool(forKey: "openAfterExtract")
        defaultFormat = CreateFormat(rawValue: d.string(forKey: "defaultFormat") ?? "") ?? .zip
        defaultLevel = CompressionLevel(rawValue: d.string(forKey: "compressionLevel") ?? "") ?? .normal
        storeOnly = d.bool(forKey: "storeOnly")
        defaultEncryption = ZipWriter.Encryption(rawValue: d.string(forKey: "encryption") ?? "") ?? .aes256
        excludeSystemFiles = d.bool(forKey: "excludeJunk")
        showHiddenFiles = d.bool(forKey: "showHidden")
        hideMacJunkInArchives = d.bool(forKey: "hideJunkInArchives")
        useTrash = d.bool(forKey: "useTrash")
        biometricLock = d.bool(forKey: "biometricLock")
        rememberPasswords = d.bool(forKey: "rememberPasswords")
        sort = SortOrder(rawValue: d.string(forKey: "sort") ?? "") ?? .name
        sortAscending = d.bool(forKey: "sortAscending")
        foldersFirst = d.bool(forKey: "foldersFirst")
        gridLayout = d.bool(forKey: "gridLayout")
    }
}

/// Elemento della libreria.
struct FileItem: Identifiable, Hashable {
    let url: URL
    let isDirectory: Bool
    let size: Int64
    let modified: Date
    let created: Date
    let childCount: Int?
    var id: URL { url }
    var name: String { url.lastPathComponent }
    var kind: FileKind { FileKind.of(url, isDirectory: isDirectory) }

    static func load(_ url: URL) -> FileItem {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey])
        let dir = v?.isDirectory ?? false
        let count = dir ? (try? FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") }.count) : nil
        return FileItem(url: url, isDirectory: dir, size: Int64(v?.fileSize ?? 0),
                        modified: v?.contentModificationDate ?? .distantPast, created: v?.creationDate ?? .distantPast,
                        childCount: count)
    }
}

/// Stato condiviso: preferiti, recenti, password ricordate, operazioni in corso e versione della libreria.
@MainActor
@Observable
final class LibraryStore {
    /// Incrementato a ogni modifica: le viste ricaricano le cartelle.
    var revision = 0
    var favorites: [String] = UserDefaults.standard.stringArray(forKey: "favorites") ?? [] {
        didSet { UserDefaults.standard.set(favorites, forKey: "favorites") }
    }
    var recents: [String] = UserDefaults.standard.stringArray(forKey: "recents") ?? [] {
        didSet { UserDefaults.standard.set(recents, forKey: "recents") }
    }
    /// File da aprire subito (da "Apri con…" o dalla condivisione).
    var pendingOpen: URL?
    var clipboard: (urls: [URL], cut: Bool)?
    var operation: RunningOperation?
    var toast: String?

    func refresh() { revision &+= 1 }

    func isFavorite(_ url: URL) -> Bool { favorites.contains(Workspace.relativePath(url)) }

    func toggleFavorite(_ url: URL) {
        let rel = Workspace.relativePath(url)
        if let i = favorites.firstIndex(of: rel) { favorites.remove(at: i) } else { favorites.insert(rel, at: 0) }
    }

    func noteOpened(_ url: URL) {
        let rel = Workspace.relativePath(url)
        guard !rel.hasPrefix("/") else { return }
        recents.removeAll { $0 == rel }
        recents.insert(rel, at: 0)
        if recents.count > 40 { recents.removeLast(recents.count - 40) }
    }

    /// Aggiorna preferiti e recenti dopo rinomina/spostamento.
    func relocate(from old: URL, to new: URL) {
        let o = Workspace.relativePath(old), n = Workspace.relativePath(new)
        func fix(_ p: String) -> String {
            if p == o { return n }
            if p.hasPrefix(o + "/") { return n + p.dropFirst(o.count) }
            return p
        }
        favorites = favorites.map(fix)
        recents = recents.map(fix)
    }

    func forget(_ url: URL) {
        let rel = Workspace.relativePath(url)
        favorites.removeAll { $0 == rel || $0.hasPrefix(rel + "/") }
        recents.removeAll { $0 == rel || $0.hasPrefix(rel + "/") }
    }

    func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            if toast == text { toast = nil }
        }
    }

    // MARK: Operazioni lunghe

    /// Esegue un lavoro in background mostrando il pannello di avanzamento annullabile.
    func run(_ title: String, symbol: String = "gearshape.2.fill",
             _ work: @escaping @Sendable (ArchiveProgress) throws -> String?) async -> Bool {
        let progress = ArchiveProgress()
        let op = RunningOperation(title: title, symbol: symbol, progress: progress)
        operation = op
        progress.onUpdate = { [weak op] f, c in
            Task { @MainActor in
                op?.fraction = f
                op?.detail = c
            }
        }
        let result: Result<String?, Error> = await Task.detached(priority: .userInitiated) {
            Result { try work(progress) }
        }.value
        operation = nil
        refresh()
        switch result {
        case .success(let message):
            if let message { showToast(message) }
            return true
        case .failure(let error):
            if (error as? ArchiveError) != .cancelled { errorMessage = error.localizedDescription } else { showToast("Annullato") }
            return false
        }
    }

    var errorMessage: String?
}

@Observable
final class RunningOperation: Identifiable {
    let id = UUID()
    let title: String
    let symbol: String
    let progress: ArchiveProgress
    var fraction: Double = 0
    var detail: String = ""

    init(title: String, symbol: String, progress: ArchiveProgress) {
        self.title = title
        self.symbol = symbol
        self.progress = progress
    }
}

/// Password degli archivi nel portachiavi (facoltativo, per percorso).
enum PasswordVault {
    private static let service = "com.iamgasgass.izeta.archives"

    static func save(_ password: String, for url: URL) {
        let account = Workspace.relativePath(url)
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(password.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(for url: URL) -> String? { load(account: Workspace.relativePath(url)) }

    private static func load(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// Le password da provare su un archivio: prima la sua, poi tutte le altre ricordate.
    static func candidates(for url: URL) -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
        var out: CFTypeRef?
        var list = load(for: url).map { [$0] } ?? []
        // per il portachiavi i valori non si possono chiedere insieme all'elenco completo: uno alla volta
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] {
            for item in items {
                guard let account = item[kSecAttrAccount as String] as? String else { continue }
                if let p = load(account: account), !list.contains(p) { list.append(p) }
            }
        }
        return list
    }

    static func removeAll() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }
}
