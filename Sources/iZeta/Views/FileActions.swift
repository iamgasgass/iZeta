import SwiftUI
import UIKit

/// Fogli e richieste condivisi dalle viste che mostrano file.
enum FileSheet: Identifiable {
    case compress([URL], into: URL)
    case extract(URL, into: URL)
    case move([URL], copy: Bool)
    case info(URL)
    case share([URL])
    case export([URL])
    case rename(URL)
    case convert(URL, password: String?)
    case split(URL)

    var id: String {
        switch self {
        case .compress(let u, _): return "c" + u.map(\.path).joined()
        case .extract(let u, _): return "e" + u.path
        case .move(let u, let c): return "m\(c)" + u.map(\.path).joined()
        case .info(let u): return "i" + u.path
        case .share(let u): return "s" + u.map(\.path).joined()
        case .export(let u): return "x" + u.map(\.path).joined()
        case .rename(let u): return "r" + u.path
        case .convert(let u, _): return "v" + u.path
        case .split(let u): return "p" + u.path
        }
    }
}

extension View {
    /// Presenta i fogli comuni delle azioni sui file.
    func fileSheets(_ sheet: Binding<FileSheet?>) -> some View {
        self.sheet(item: sheet) { s in
            switch s {
            case .compress(let urls, let dir): CompressSheet(sources: urls, destinationFolder: dir)
            case .extract(let url, let dir): ExtractSheet(archive: url, destinationParent: dir)
            case .move(let urls, let copy): FolderPicker(items: urls, copy: copy)
            case .info(let url): FileInfoSheet(url: url)
            case .share(let urls): ShareSheet(items: urls).presentationDetents([.medium, .large])
            case .export(let urls): ExportPicker(urls: urls)
            case .rename(let url): RenameSheet(url: url)
            case .convert(let url, let password):
                CompressSheet(sources: [url], destinationFolder: url.deletingLastPathComponent(), converting: true, sourcePassword: password)
            case .split(let url): SplitSheet(url: url).presentationDetents([.medium, .large])
            }
        }
    }
}

enum Extraction {
    /// Calcola la destinazione evitando una doppia cartella quando l'archivio ha una sola radice.
    static func plan(reader: ArchiveReader, archive: URL, parent: URL, intoFolder: Bool) -> (URL, String) {
        let roots = Set(reader.entries.map { $0.path.split(separator: "/").first.map(String.init) ?? $0.path })
        if roots.count == 1, let root = roots.first {
            let rootIsDir = reader.entries.contains { $0.path.hasPrefix(root + "/") }
            if rootIsDir {
                return (FileOps.uniqueURL(parent.appendingPathComponent(root, isDirectory: true)), root)
            }
            return (parent, "")
        }
        if !intoFolder { return (parent, "") }
        return (FileOps.uniqueURL(parent.appendingPathComponent(FileOps.archiveBaseName(archive), isDirectory: true)), "")
    }

    /// "Estrai qui": senza domande se l'archivio non è protetto; altrimenti apre il foglio.
    @MainActor
    static func quick(_ archive: URL, library: LibraryStore, settings: AppSettings, sheet: Binding<FileSheet?>) {
        Task {
            if await run(archive, library: library, settings: settings) {
                sheet.wrappedValue = .extract(archive, into: archive.deletingLastPathComponent())
            }
        }
    }

    /// Più archivi, uno dopo l'altro. Quelli protetti da una password sconosciuta si estraggono singolarmente.
    @MainActor
    static func many(_ archives: [URL], library: LibraryStore, settings: AppSettings) {
        Task {
            var locked: [String] = []
            for a in archives {
                if await run(a, library: library, settings: settings) { locked.append(a.lastPathComponent) }
            }
            if !locked.isEmpty {
                library.errorMessage = "Serve la password per: \(locked.joined(separator: ", ")). Estraili uno alla volta."
            }
        }
    }

    /// Sposta nel Cestino un archivio, con tutte le sue parti se è diviso.
    static func trash(_ archive: URL) {
        let parts = (try? Volumes.series(for: archive))?.parts ?? [archive]
        for p in parts { try? FileOps.moveToTrash(p) }
    }

    /// Estrae accanto all'archivio. Restituisce vero se serve la password.
    @MainActor
    private static func run(_ archive: URL, library: LibraryStore, settings: AppSettings) async -> Bool {
        let parent = archive.deletingLastPathComponent()
        let remembered = settings.rememberPasswords ? PasswordVault.candidates(for: archive) : []
        let overwrite = settings.overwrite
        let intoFolder = settings.extractIntoFolder
        let deleteAfter = settings.deleteArchiveAfterExtract
        let hideJunk = settings.hideMacJunkInArchives
        var needsSheet = false
        let ok = await library.run("Estrazione di \(archive.lastPathComponent)", symbol: "arrow.up.bin.fill") { progress in
            let reader: ArchiveReader
            let password: String?
            do {
                (reader, password) = try ArchiveService.open(archive, tryingPasswords: remembered, progress: progress)
            } catch ArchiveError.passwordRequired {
                needsSheet = true
                return nil
            }
            if reader.needsPassword && password == nil {
                needsSheet = true
                return nil
            }
            let (dest, strip) = plan(reader: reader, archive: archive, parent: parent, intoFolder: intoFolder)
            let selected = hideJunk ? reader.entries.filter { !ArchiveCreator.isJunkPath($0.path) } : nil
            let r = try ArchiveService.extract(reader, entries: selected, to: dest, password: password,
                                               overwrite: overwrite, stripPrefix: strip, progress: progress)
            if deleteAfter && r.failures.isEmpty { trash(archive) }
            if !r.failures.isEmpty {
                let first = r.failures.prefix(3).map { "\($0.0): \($0.1)" }.joined(separator: "\n")
                throw ArchiveError.io(r.summary + ":\n" + first)
            }
            return r.summary
        }
        return ok && needsSheet
    }
}


/// Menu contestuale standard di un file o cartella.
struct FileContextMenu: View {
    let item: FileItem
    @Binding var sheet: FileSheet?
    var onDelete: () -> Void
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let folder = item.url.deletingLastPathComponent()
        if ArchiveService.isArchive(item.url) || ArchiveFormat.fromExtension(item.url) != nil {
            Section {
                Button { Extraction.quick(item.url, library: library, settings: settings, sheet: $sheet) } label: {
                    Label("Estrai qui", systemImage: "arrow.up.bin")
                }
                Button { sheet = .extract(item.url, into: folder) } label: {
                    Label("Estrai in…", systemImage: "arrow.up.bin.fill")
                }
                Button { sheet = .convert(item.url, password: nil) } label: {
                    Label("Converti in…", systemImage: "arrow.triangle.2.circlepath")
                }
                if Volumes.isPart(item.url) {
                    Button { joinParts(item.url, library: library) } label: { Label("Unisci le parti", systemImage: "arrow.triangle.merge") }
                }
            }
        }
        Section {
            Button { sheet = .compress([item.url], into: folder) } label: { Label("Comprimi…", systemImage: "archivebox") }
            Button { sheet = .share([item.url]) } label: { Label("Condividi", systemImage: "square.and.arrow.up") }
            Button { sheet = .export([item.url]) } label: { Label("Salva in File…", systemImage: "folder.badge.plus") }
            if !item.isDirectory && item.size > 1_000_000 && !Volumes.isPart(item.url) {
                Button { sheet = .split(item.url) } label: { Label("Dividi in parti…", systemImage: "square.split.2x1") }
            }
        }
        Section {
            Button { sheet = .rename(item.url) } label: { Label("Rinomina", systemImage: "pencil") }
            Button {
                if let d = try? FileOps.duplicate(item.url) { library.refresh(); library.showToast("Creato \(d.lastPathComponent)") }
            } label: { Label("Duplica", systemImage: "plus.square.on.square") }
            Button { sheet = .move([item.url], copy: false) } label: { Label("Sposta…", systemImage: "folder") }
            Button { sheet = .move([item.url], copy: true) } label: { Label("Copia in…", systemImage: "doc.on.doc") }
            Button { library.clipboard = ([item.url], false); library.showToast("Copiato negli appunti") } label: {
                Label("Copia", systemImage: "doc.on.clipboard")
            }
            Button { library.clipboard = ([item.url], true); library.showToast("Pronto per essere spostato") } label: {
                Label("Taglia", systemImage: "scissors")
            }
        }
        Section {
            Button { library.toggleFavorite(item.url) } label: {
                library.isFavorite(item.url)
                    ? Label("Rimuovi dai preferiti", systemImage: "star.slash")
                    : Label("Aggiungi ai preferiti", systemImage: "star")
            }
            Button { sheet = .info(item.url) } label: { Label("Informazioni", systemImage: "info.circle") }
        }
        if item.isDirectory {
            Menu {
                FolderColorMenu(url: item.url)
            } label: {
                Label("Colore cartella", systemImage: "paintpalette")
            }
        }
        Button(role: .destructive, action: onDelete) { Label("Elimina", systemImage: "trash") }
    }
}

/// Ricompone il file originale dalle parti ".001", ".002"…
@MainActor
func joinParts(_ url: URL, library: LibraryStore) {
    Task {
        _ = await library.run("Unione di \(url.deletingPathExtension().lastPathComponent)", symbol: "arrow.triangle.merge") { progress in
            guard let series = try Volumes.series(for: url), !series.isSplitZip else { throw ArchiveError.io("Parti non trovate.") }
            let dst = FileOps.uniqueURL(url.deletingLastPathComponent().appendingPathComponent(series.joinedName))
            try Volumes.join(series.parts, to: dst, progress: progress)
            return "Creato \(dst.lastPathComponent) da \(series.parts.count) parti"
        }
    }
}

/// Elimina (o sposta nel cestino) gli elementi indicati.
@MainActor
func deleteItems(_ urls: [URL], library: LibraryStore, settings: AppSettings) {
    var failed = 0
    for u in urls {
        do {
            if settings.useTrash { try FileOps.moveToTrash(u) } else { try FileManager.default.removeItem(at: u) }
            library.forget(u)
        } catch { failed += 1 }
    }
    library.refresh()
    if failed > 0 { library.errorMessage = "\(failed) elementi non sono stati eliminati." }
    else { library.showToast(settings.useTrash ? "Spostato nel Cestino" : "Eliminato") }
}

/// Incolla gli appunti interni nella cartella.
@MainActor
func pasteClipboard(into folder: URL, library: LibraryStore) {
    guard let clip = library.clipboard else { return }
    var count = 0
    for u in clip.urls {
        do {
            if clip.cut {
                let dst = try FileOps.move(u, into: folder)
                library.relocate(from: u, to: dst)
            } else {
                _ = try FileOps.copy(u, into: folder)
            }
            count += 1
        } catch {
            library.errorMessage = error.localizedDescription
        }
    }
    if clip.cut { library.clipboard = nil }
    library.refresh()
    library.showToast("Incollati \(count) elementi")
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// Esporta copie verso l'app File (iCloud Drive, Google Drive, Dropbox, OneDrive, chiavette USB…).
struct ExportPicker: UIViewControllerRepresentable {
    let urls: [URL]
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { dismiss() }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { dismiss() }
    }
}
