import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Esplora una cartella della libreria.
struct BrowserView: View {
    let folder: URL
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(BrowserTabs.self) private var tabs
    @State private var items: [FileItem] = []
    @State private var query = ""
    @State private var deepResults: [FileItem]?
    @State private var selecting = false
    @State private var selection = Set<URL>()
    @State private var sheet: FileSheet?
    @State private var importing = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var newFolder = false
    @State private var newText = false
    @State private var newName = ""
    @State private var scanning = false
    @State private var confirmDelete: [URL]?
    @State private var panel: Panel?

    private enum Panel: String, Identifiable {
        case tabs, clipboard, search
        var id: String { rawValue }
    }

    private var isRoot: Bool { FileOps.sameLocation(folder, Workspace.documents) }
    private var title: String { isRoot ? "iZeta" : folder.lastPathComponent }

    private var shown: [FileItem] {
        if let deepResults { return deepResults }
        guard !query.isEmpty else { return items }
        return items.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(isRoot ? .large : .inline)
            .searchable(text: $query, prompt: "Cerca in questa cartella")
            .onSubmit(of: .search) { searchDeep() }
            .onChange(of: query) { _, q in if q.isEmpty { deepResults = nil } }
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .onAppear { tabs.note(folder) }
            .sheet(item: $panel) { p in
                switch p {
                case .tabs: TabsSheet()
                case .clipboard: ClipboardSheet(folder: folder)
                case .search: SearchSheet(folder: folder)
                }
            }
            .task(id: library.revision) { reload() }
            .onChange(of: settings.sort) { _, _ in reload() }
            .onChange(of: settings.sortAscending) { _, _ in reload() }
            .onChange(of: settings.showHiddenFiles) { _, _ in reload() }
            .refreshable { reload() }
            #if DEBUG
            .onAppear {
                if isRoot && ProcessInfo.processInfo.arguments.contains("-ShowCompress") {
                    sheet = .compress([folder.appendingPathComponent("Progetti"), folder.appendingPathComponent("Leggimi.txt")], into: folder)
                }
                if isRoot && ProcessInfo.processInfo.arguments.contains("-ShowMakeDeb") {
                    sheet = .makeDeb([folder.appendingPathComponent("Progetti")], into: folder)
                }
            }
            #endif
            .fileSheets($sheet)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
                importFiles(result)
            }
            .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: nil,
                          matching: .any(of: [.images, .videos, .livePhotos]), preferredItemEncoding: .current)
            .onChange(of: photoItems) { _, list in importPhotos(list) }
            .fullScreenCover(isPresented: $scanning) {
                DocumentScanner(folder: folder).ignoresSafeArea()
            }
            .alert("Nuova cartella", isPresented: $newFolder) {
                TextField("Nome", text: $newName)
                Button("Crea") { createFolder() }
                Button("Annulla", role: .cancel) {}
            }
            .alert("Nuovo file di testo", isPresented: $newText) {
                TextField("Nome", text: $newName)
                Button("Crea") { createTextFile() }
                Button("Annulla", role: .cancel) {}
            }
            .confirmationDialog(deleteTitle, isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                                titleVisibility: .visible) {
                Button(settings.useTrash ? "Sposta nel Cestino" : "Elimina definitivamente", role: .destructive) {
                    if let urls = confirmDelete { deleteItems(urls, library: library, settings: settings) }
                    selection.removeAll()
                    selecting = false
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                for u in urls { _ = try? FileOps.importExternal(u, into: folder) }
                library.refresh()
                return true
            }
    }

    @ViewBuilder private var bottomBar: some View {
        if selecting { selectionBar } else {
            VStack(spacing: 8) {
                MiniPlayer()
                if settings.showBar && !settings.barActions.isEmpty { commandBar }
            }
        }
    }

    private var deleteTitle: String {
        let n = confirmDelete?.count ?? 0
        return n == 1 ? "Eliminare «\(confirmDelete?.first?.lastPathComponent ?? "")»?" : "Eliminare \(n) elementi?"
    }

    @ViewBuilder private var content: some View {
        if shown.isEmpty {
            GlassScreen {
                if isRoot && query.isEmpty { welcome }
                GlassEmptyState(symbol: query.isEmpty ? "tray" : "magnifyingglass",
                                title: query.isEmpty ? "Cartella vuota" : "Nessun risultato",
                                message: query.isEmpty
                                    ? "Importa file dall'app File, da Foto, dal Wi-Fi o con «Apri con iZeta» da qualsiasi app."
                                    : "Premi Cerca sulla tastiera per cercare anche nelle sottocartelle.")
                if query.isEmpty { quickImport }
            }
        } else if settings.gridLayout {
            GlassScreen {
                header
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 140), spacing: 14, alignment: .top)], spacing: 26) {
                    ForEach(shown) { item in
                        cell(item) { FileGridCell(item: item, selected: selecting ? selection.contains(item.url) : nil) }
                    }
                }
            }
        } else {
            GlassList {
                header.glassListRow()
                ForEach(shown) { item in
                    cell(item) {
                        FileRow(item: item, selected: selecting ? selection.contains(item.url) : nil,
                                favorite: library.isFavorite(item.url))
                    }
                    .glassListRow(top: 4, bottom: 4)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { confirmDelete = [item.url] } label: { Label("Elimina", systemImage: "trash") }
                        Button { sheet = .share([item.url]) } label: { Label("Condividi", systemImage: "square.and.arrow.up") }
                            .tint(.blue)
                    }
                    .swipeActions(edge: .leading) {
                        if ArchiveService.isArchive(item.url) {
                            Button { Extraction.quick(item.url, library: library, settings: settings, sheet: $sheet) } label: {
                                Label("Estrai", systemImage: "arrow.up.bin")
                            }.tint(.orange)
                        } else {
                            Button { sheet = .compress([item.url], into: folder) } label: {
                                Label("Comprimi", systemImage: "archivebox")
                            }.tint(.indigo)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func cell<C: View>(_ item: FileItem, @ViewBuilder label: () -> C) -> some View {
        if selecting {
            Button {
                if selection.contains(item.url) { selection.remove(item.url) } else { selection.insert(item.url) }
            } label: { label() }
            .buttonStyle(.plain)
        } else {
            Group {
                if settings.gridLayout {
                    NavigationLink(value: item.url) { label() }
                        .buttonStyle(.plain)
                } else {
                    // nell'elenco il collegamento resta invisibile dietro la riga:
                    // tutta la riga è toccabile e non compare la seconda freccia di sistema
                    label()
                        .background { NavigationLink(value: item.url) { EmptyView() }.opacity(0) }
                }
            }
                .contextMenu {
                    FileContextMenu(item: item, sheet: $sheet) { confirmDelete = [item.url] }
                } preview: {
                    FileThumbnail(url: item.url, kind: item.kind, size: 220).padding(20)
                }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            GlassStatusPill(title: "\(shown.count) elementi", symbol: "square.stack.3d.up.fill")
            if deepResults != nil { GlassStatusPill(title: "Ricerca completa", symbol: "magnifyingglass") }
            Spacer()
            Menu {
                sortMenu
            } label: {
                GlassStatusPill(title: settings.sort.label, symbol: settings.sortAscending ? "arrow.up" : "arrow.down")
            }
        }
    }

    private var welcome: some View {
        GlassHeroCard(eyebrow: "ARCHIVI E FILE", title: "Benvenuto in iZeta",
                      subtitle: "ZIP · RAR · 7Z · TAR · GZ · XZ · ZST · ISO · CAB e altri 20 formati")
    }

    private var quickImport: some View {
        VStack(spacing: 10) {
            Button { importing = true } label: { Label("Importa dall'app File", systemImage: "folder.badge.plus") }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
            Button { showPhotos = true } label: { Label("Importa da Foto", systemImage: "photo.on.rectangle") }
                .buttonStyle(LiquidGlassButtonStyle())
        }
    }

    @ViewBuilder private var sortMenu: some View {
        @Bindable var s = settings
        Picker("Ordina per", selection: $s.sort) {
            ForEach(AppSettings.SortOrder.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
        }
        Toggle("Crescente", isOn: $s.sortAscending)
        Toggle("Cartelle in alto", isOn: $s.foldersFirst)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                Button("Fine") { selecting = false; selection.removeAll() }
            } else {
                Menu {
                    Button { selecting = true } label: { Label("Seleziona", systemImage: "checkmark.circle") }
                    Section {
                        Button { panel = .search } label: { Label("Ricerca avanzata", systemImage: "magnifyingglass") }
                        Button { panel = .tabs } label: { Label("Schede (\(tabs.tabs.count))", systemImage: "square.on.square") }
                        Button { panel = .clipboard } label: { Label("Appunti", systemImage: "doc.on.clipboard") }
                        NavigationLink { DiskUsageView(folder: folder) } label: { Label("Spazio occupato", systemImage: "chart.pie") }
                        if !isRoot {
                            Button { sheet = .info(folder) } label: { Label("Informazioni sulla cartella", systemImage: "info.circle") }
                        }
                        if DebPackage.isPackageFolder(folder) {
                            Button { sheet = .makeDeb([folder], into: folder.deletingLastPathComponent()) } label: {
                                Label("Crea pacchetto DEB…", systemImage: "shippingbox")
                            }
                        }
                    }
                    Section {
                        @Bindable var s = settings
                        Picker("Vista", selection: $s.gridLayout) {
                            Label("Elenco", systemImage: "list.bullet").tag(false)
                            Label("Griglia", systemImage: "square.grid.2x2").tag(true)
                        }
                    }
                    Section("Ordina") { sortMenu }
                    Section {
                        if !isRoot {
                            Menu {
                                FolderColorMenu(url: folder)
                            } label: {
                                Label("Colore di questa cartella", systemImage: "paintpalette")
                            }
                        }
                        Menu {
                            DefaultFolderColorMenu()
                        } label: {
                            Label("Colore delle cartelle", systemImage: "folder")
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if !selecting {
                Menu { createMenu } label: { Image(systemName: "plus") }
            }
        }
    }

    @ViewBuilder private var createMenu: some View {
        Button { newName = "Nuova cartella"; newFolder = true } label: { Label("Nuova cartella", systemImage: "folder.badge.plus") }
        Button { newName = "Nota.txt"; newText = true } label: { Label("Nuovo file di testo", systemImage: "doc.badge.plus") }
        Divider()
        Button { importing = true } label: { Label("Importa da File", systemImage: "square.and.arrow.down") }
        Button { showPhotos = true } label: { Label("Importa da Foto", systemImage: "photo.on.rectangle") }
        Button { scanning = true } label: { Label("Scansiona documento", systemImage: "doc.viewfinder") }
        if UIPasteboard.general.hasURLs || UIPasteboard.general.hasImages || UIPasteboard.general.hasStrings {
            Button { pasteSystem() } label: { Label("Incolla dagli appunti di sistema", systemImage: "list.clipboard") }
        }
        if let clip = library.clipboard {
            Button { pasteClipboard(into: folder, library: library) } label: {
                Label(clip.cut ? "Sposta qui (\(clip.urls.count))" : "Incolla (\(clip.urls.count))", systemImage: "doc.on.clipboard")
            }
        }
    }

    /// Barra dei comandi con i pulsanti scelti nelle impostazioni.
    private var commandBar: some View {
        HStack(spacing: 6) {
            ForEach(settings.barActions) { a in
                switch a {
                case .create: Menu { createMenu } label: { barLabel(a.label, a.symbol) }.buttonStyle(.plain)
                case .favorites:
                    Menu {
                        ForEach(library.favorites, id: \.self) { rel in
                            let u = Workspace.url(forRelative: rel)
                            Button(u.lastPathComponent) { library.pendingOpen = u }
                        }
                        if library.favorites.isEmpty { Text("Nessun preferito") }
                    } label: { barLabel(a.label, a.symbol) }.buttonStyle(.plain)
                case .usage: NavigationLink { DiskUsageView(folder: folder) } label: { barLabel(a.label, a.symbol) }.buttonStyle(.plain)
                case .tabs: barButton(tabs.tabs.count > 1 ? "Schede (\(tabs.tabs.count))" : a.label, a.symbol) { panel = .tabs }
                case .clipboard:
                    barButton(library.clipboard.map { "Appunti (\($0.urls.count))" } ?? a.label, a.symbol) { panel = .clipboard }
                case .search: barButton(a.label, a.symbol) { panel = .search }
                case .select: barButton(a.label, a.symbol) { selecting = true }
                case .layout: barButton(a.label, settings.gridLayout ? "list.bullet" : "square.grid.2x2") { settings.gridLayout.toggle() }
                case .hidden: barButton(a.label, settings.showHiddenFiles ? "eye.slash" : "eye") { settings.showHiddenFiles.toggle() }
                case .home: barButton(a.label, a.symbol) { tabs.open(Workspace.documents) }
                }
            }
        }
        .padding(8)
        .liquidGlassCard(cornerRadius: 26)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    private var selectionBar: some View {
        let urls = Array(selection)
        let enabled = !urls.isEmpty
        return HStack(spacing: 6) {
            barButton("Tutti", "checklist") {
                selection = selection.count == shown.count ? [] : Set(shown.map(\.url))
            }
            barButton("Comprimi", "archivebox") { sheet = .compress(urls, into: folder) }.disabled(!enabled)
            if urls.count == 1, let u = urls.first, ArchiveService.isArchive(u) {
                barButton("Estrai", "arrow.up.bin") { sheet = .extract(u, into: folder) }
            } else if urls.contains(where: ArchiveService.isArchive) {
                barButton("Estrai", "arrow.up.bin") { extractMany(urls.filter(ArchiveService.isArchive)) }
            }
            barButton("Sposta", "folder") { sheet = .move(urls, copy: false) }.disabled(!enabled)
            Menu {
                Button { library.clipboard = (urls, false); endSelection(); library.showToast("Copiati negli Appunti") } label: { Label("Copia", systemImage: "doc.on.clipboard") }
                Button { library.clipboard = (urls, true); endSelection(); library.showToast("Pronti per essere spostati") } label: { Label("Taglia", systemImage: "scissors") }
                if library.clipboard != nil {
                    Button { library.addToClipboard(urls); endSelection() } label: { Label("Aggiungi agli Appunti", systemImage: "plus.rectangle.on.rectangle") }
                }
                Button { sheet = .move(urls, copy: true) } label: { Label("Copia in…", systemImage: "doc.on.doc") }
                Button { sheet = .batchRename(ordered) } label: { Label("Rinomina…", systemImage: "pencil") }
                Button { sheet = .permissions(urls) } label: { Label("Permessi…", systemImage: "lock.rectangle") }
                Button { createLinks(to: urls, in: folder, library: library); endSelection() } label: { Label("Crea collegamenti", systemImage: "link") }
                Button { sheet = .makeDeb(ordered, into: folder) } label: { Label("Crea pacchetto DEB…", systemImage: "shippingbox") }
                Button { sheet = .export(urls) } label: { Label("Salva in File…", systemImage: "folder.badge.plus") }
                Button { sheet = .share(urls) } label: { Label("Condividi", systemImage: "square.and.arrow.up") }
            } label: { barLabel("Altro", "ellipsis.circle") }
            .buttonStyle(.plain)
            .disabled(!enabled)
            barButton("Elimina", "trash") { confirmDelete = urls }.disabled(!enabled)
        }
        .padding(8)
        .liquidGlassCard(cornerRadius: 26)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    private func barButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(title, symbol) }.buttonStyle(.plain)
    }

    private func barLabel(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(height: 20)
            Text(title).font(.system(size: 10, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    /// Elementi scelti, nell'ordine in cui compaiono a schermo (conta per la numerazione).
    private var ordered: [URL] { shown.map(\.url).filter(selection.contains) }

    private func endSelection() {
        selecting = false
        selection.removeAll()
    }

    // MARK: Dati

    private func reload() {
        let fm = FileManager.default
        let opts: FileManager.DirectoryEnumerationOptions = settings.showHiddenFiles ? [] : [.skipsHiddenFiles]
        let urls: [URL]
        do { urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: opts) } catch {
            urls = []
            // cartella eliminata o permessi tolti: meglio dirlo che mostrarla vuota
            if fm.fileExists(atPath: folder.path) { library.errorMessage = error.localizedDescription }
        }
        var list = urls.filter { !(isRoot && $0.lastPathComponent == "Inbox") }.map(FileItem.load)
        let asc = settings.sortAscending
        list.sort { a, b in
            if settings.foldersFirst && a.isDirectory != b.isDirectory { return a.isDirectory }
            let r: Bool
            switch settings.sort {
            case .name: r = a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .date: r = a.modified < b.modified
            case .size: r = a.size < b.size
            case .kind: r = a.kind.rawValue == b.kind.rawValue
                ? a.name.localizedStandardCompare(b.name) == .orderedAscending : a.kind.rawValue < b.kind.rawValue
            }
            return asc ? r : !r
        }
        items = list
        selection = selection.filter { u in list.contains { $0.url == u } }
        if !query.isEmpty && deepResults != nil { searchDeep() }
    }

    private func searchDeep() {
        guard !query.isEmpty else { deepResults = nil; return }
        let q = query
        let root = folder
        Task.detached {
            var found: [FileItem] = []
            let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            while let u = en?.nextObject() as? URL {
                if u.lastPathComponent.localizedCaseInsensitiveContains(q) { found.append(FileItem.load(u)) }
                if found.count >= 500 { break }
            }
            await MainActor.run { deepResults = found }
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        var n = 0
        for u in urls {
            if (try? FileOps.importExternal(u, into: folder)) != nil { n += 1 }
        }
        library.refresh()
        library.showToast("Importati \(n) elementi")
    }

    private func importPhotos(_ list: [PhotosPickerItem]) {
        guard !list.isEmpty else { return }
        let dest = folder
        photoItems = []
        Task {
            _ = await library.run("Importazione da Foto", symbol: "photo.on.rectangle") { progress in
                var n = 0
                for (i, item) in list.enumerated() {
                    try progress.check()
                    progress.update(Double(i) / Double(list.count), "Elemento \(i + 1) di \(list.count)")
                    let sem = DispatchSemaphore(value: 0)
                    var picked: PickedFile?
                    Task {
                        picked = try? await item.loadTransferable(type: PickedFile.self)
                        sem.signal()
                    }
                    sem.wait()
                    if let picked {
                        let dst = FileOps.uniqueURL(dest.appendingPathComponent(picked.url.lastPathComponent))
                        try? FileManager.default.moveItem(at: picked.url, to: dst)
                        n += 1
                    }
                }
                return "Importati \(n) elementi da Foto"
            }
        }
    }

    private func pasteSystem() {
        let pb = UIPasteboard.general
        var n = 0
        if let urls = pb.urls {
            for u in urls where u.isFileURL { if (try? FileOps.importExternal(u, into: folder)) != nil { n += 1 } }
        }
        if n == 0, let images = pb.images {
            for img in images {
                if let d = img.pngData() {
                    let u = FileOps.uniqueURL(folder.appendingPathComponent("Immagine incollata.png"))
                    try? d.write(to: u); n += 1
                }
            }
        }
        if n == 0, let s = pb.string {
            let u = FileOps.uniqueURL(folder.appendingPathComponent("Testo incollato.txt"))
            try? Data(s.utf8).write(to: u); n += 1
        }
        library.refresh()
        library.showToast("Incollati \(n) elementi")
    }

    private func createFolder() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let u = FileOps.uniqueURL(folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"), isDirectory: true))
        do { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        catch { library.errorMessage = error.localizedDescription }
        library.refresh()
    }

    private func createTextFile() {
        var name = newName.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty else { return }
        if (name as NSString).pathExtension.isEmpty { name += ".txt" }
        let u = FileOps.uniqueURL(folder.appendingPathComponent(name))
        FileManager.default.createFile(atPath: u.path, contents: Data())
        library.refresh()
        library.pendingOpen = u
    }

    private func extractMany(_ archives: [URL]) {
        selecting = false
        selection.removeAll()
        Extraction.many(archives, library: library, settings: settings)
    }
}

/// Elemento da Foto salvato come file (conserva il nome e il formato originali: HEIC, MOV, ProRAW…).
struct PickedFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let dir = Workspace.temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return PickedFile(url: dst)
        }
    }
}
