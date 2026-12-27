import SwiftUI

/// Domanda sui nomi già presenti durante una copia o uno spostamento.
struct ConflictPanel: View {
    @Environment(LibraryStore.self) private var library
    @State private var forAll = false

    var body: some View {
        if let p = library.pendingTransfer, let u = p.conflicts.first {
            let existing = p.folder.appendingPathComponent(u.lastPathComponent)
            let folders = Transfer.isFolder(u) && Transfer.isFolder(existing)
            ZStack {
                Color.black.opacity(0.28).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    GlassSectionHeading(title: "Esiste già", subtitle: "«\(u.lastPathComponent)» è già presente in «\(Workspace.displayPath(p.folder))».",
                                        symbol: "doc.on.doc.fill")
                    HStack(alignment: .top, spacing: 14) {
                        side("Nuovo", u)
                        side("Presente", existing)
                    }
                    if p.conflicts.count > 1 {
                        Toggle("Applica a tutti (\(p.conflicts.count))", isOn: $forAll)
                            .font(.subheadline.weight(.semibold))
                    }
                    ForEach(ConflictChoice.allCases.filter { $0 != .merge || folders || forAll && hasFolders(p) }) { c in
                        Button(c.label, role: c == .replace ? .destructive : nil) { library.resolveConflict(c, forAll: forAll) }
                            .buttonStyle(LiquidGlassButtonStyle(prominent: c == .keepBoth))
                    }
                    Button("Annulla") { library.pendingTransfer = nil }
                        .buttonStyle(LiquidGlassButtonStyle())
                }
                .glassSection()
                .frame(maxWidth: 440)
                .padding(22)
            }
        }
    }

    private func hasFolders(_ p: PendingTransfer) -> Bool {
        p.conflicts.contains { Transfer.isFolder($0) && Transfer.isFolder(p.folder.appendingPathComponent($0.lastPathComponent)) }
    }

    private func side(_ title: String, _ url: URL) -> some View {
        let item = FileItem.load(url)
        return VStack(alignment: .leading, spacing: 4) {
            GlassFieldLabel(title)
            Text(item.isDirectory ? "\(item.childCount ?? 0) elementi" : item.size.byteString).font(.subheadline.weight(.semibold))
            Text(item.modified.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Elenco delle schede aperte.
struct TabsSheet: View {
    @Environment(BrowserTabs.self) private var tabs
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GlassList {
                ForEach(tabs.tabs) { t in
                    HStack(spacing: 12) {
                        Button {
                            tabs.select(t.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                FileThumbnail(url: t.location, kind: .folder, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(FileOps.sameLocation(t.location, Workspace.documents) ? "iZeta" : t.location.lastPathComponent)
                                        .font(.system(.body, design: .rounded, weight: .semibold)).lineLimit(1)
                                    Text(Workspace.displayPath(t.location)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                                Spacer(minLength: 0)
                                if t.id == tabs.currentID { Image(systemName: "checkmark").foregroundStyle(Color.izetaAccent).fontWeight(.bold) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button { tabs.close(t.id) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.title3) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Chiudi scheda")
                    }
                    .glassRow()
                    .glassListRow(top: 4, bottom: 4)
                }
            }
            .navigationTitle(tabs.tabs.count == 1 ? "1 scheda" : "\(tabs.tabs.count) schede")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fine") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { tabs.newTab(); dismiss() } label: { Label("Nuova scheda", systemImage: "plus") }
                        if tabs.tabs.count > 1 {
                            Button(role: .destructive) { tabs.closeOthers() } label: { Label("Chiudi le altre", systemImage: "xmark") }
                        }
                    } label: { Image(systemName: "plus") } primaryAction: { tabs.newTab(); dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Contenuto degli Appunti interni: incolla, incolla come collegamento, rimuovi, svuota.
struct ClipboardSheet: View {
    let folder: URL
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GlassList {
                if let clip = library.clipboard, !clip.urls.isEmpty {
                    VStack(spacing: 10) {
                        Button { dismiss(); pasteClipboard(into: folder, library: library) } label: {
                            Label(clip.cut ? "Sposta qui" : "Incolla qui", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                        if !clip.cut {
                            Button { dismiss(); createLinks(to: clip.urls, in: folder, library: library) } label: {
                                Label("Incolla come collegamenti", systemImage: "link")
                            }
                            .buttonStyle(LiquidGlassButtonStyle())
                        }
                    }
                    .glassListRow()
                    ForEach(clip.urls, id: \.self) { u in
                        FileRow(item: FileItem.load(u))
                            .glassListRow(top: 4, bottom: 4)
                            .swipeActions {
                                Button(role: .destructive) {
                                    let left = clip.urls.filter { $0 != u }
                                    library.clipboard = left.isEmpty ? nil : (left, clip.cut)
                                } label: { Label("Rimuovi", systemImage: "minus.circle") }
                            }
                    }
                } else {
                    GlassEmptyState(symbol: "doc.on.clipboard", title: "Appunti vuoti",
                                    message: "Tieni premuto un elemento e scegli Copia o Taglia, oppure usa Seleziona per prenderne più di uno.")
                        .glassListRow()
                }
            }
            .navigationTitle("Appunti")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fine") { dismiss() } }
                if library.clipboard != nil {
                    ToolbarItem(placement: .primaryAction) { Button("Svuota") { library.clipboard = nil } }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Permessi rwx, bit speciali e applicazione anche al contenuto delle cartelle.
struct PermissionsSheet: View {
    let urls: [URL]
    @State private var value = FileMode(mode: 0o644)
    @State private var octal = ""
    @State private var recursive = false
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library

    private var hasFolder: Bool { urls.contains(where: Transfer.isFolder) }

    var body: some View {
        NavigationStack {
            GlassScreen {
                VStack(alignment: .leading, spacing: 14) {
                    GlassSectionHeading(title: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) elementi",
                                        subtitle: value.symbolic, symbol: "lock.rectangle.fill")
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
                        GridRow {
                            Text("")
                            ForEach(["Leggi", "Scrivi", "Esegui"], id: \.self) { Text($0).font(.caption.weight(.bold)).foregroundStyle(.secondary) }
                        }
                        row("Proprietario", 6)
                        row("Gruppo", 3)
                        row("Altri", 0)
                    }
                    GlassDivider()
                    toggle("Setuid", 0o4000)
                    toggle("Setgid", 0o2000)
                    toggle("Sticky", 0o1000)
                }
                .glassSection()

                VStack(alignment: .leading, spacing: 12) {
                    GlassFieldLabel("Valore ottale")
                    GlassTextFieldSurface {
                        TextField("644", text: $octal)
                            .keyboardType(.numberPad)
                            .font(.system(.body, design: .monospaced))
                            .onChange(of: octal) { _, s in if let p = FileMode(octal: s) { value = p } }
                    }
                    if hasFolder {
                        Toggle("Applica anche al contenuto", isOn: $recursive)
                        if recursive {
                            Text("Le cartelle restano sempre apribili: dove c'è «Leggi» viene aggiunto «Esegui».")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .glassSection()

                Button("Applica", action: apply)
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                    .disabled(FileMode(octal: octal) == nil)
            }
            .navigationTitle("Permessi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
        .onAppear {
            if let u = urls.first, let p = FileMode.of(u) { value = p }
            octal = value.octal
        }
    }

    private func bit(_ mask: UInt16) -> Binding<Bool> {
        Binding(get: { value.has(mask) }, set: { on in value.set(mask, on); octal = value.octal })
    }

    private func toggle(_ title: String, _ mask: UInt16) -> some View { Toggle(title, isOn: bit(mask)).font(.subheadline) }

    private func row(_ title: String, _ shift: UInt16) -> some View {
        GridRow {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach([UInt16(4), 2, 1], id: \.self) { b in
                Toggle(title, isOn: bit(b << shift)).labelsHidden()
            }
        }
    }

    private func apply() {
        let p = value, list = urls, deep = recursive
        dismiss()
        Task {
            _ = await library.run("Permessi", symbol: "lock.rectangle.fill") { _ in
                var n = 0
                for u in list { n += try FileMode.apply(p, to: u, recursive: deep) }
                return n == 1 ? "Permessi cambiati: \(p.octal)" : "Permessi cambiati su \(n) elementi"
            }
        }
    }
}

/// Rinomina di più elementi insieme, con anteprima.
struct BatchRenameSheet: View {
    let urls: [URL]
    @State private var rule = BatchRename()
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library

    var body: some View {
        let plan = Result { try rule.plan(urls) }
        NavigationStack {
            GlassScreen {
                VStack(alignment: .leading, spacing: 12) {
                    GlassSectionHeading(title: "Trova e sostituisci", symbol: "text.magnifyingglass")
                    field("Trova", $rule.find)
                    field("Sostituisci con", $rule.replacement)
                    Toggle("Espressione regolare", isOn: $rule.isRegex)
                    Toggle("Maiuscole e minuscole diverse", isOn: $rule.matchCase)
                }
                .glassSection()

                VStack(alignment: .leading, spacing: 12) {
                    GlassSectionHeading(title: "Nome", symbol: "textformat")
                    field("Nome nuovo (facoltativo)", $rule.newName)
                    field("Testo prima", $rule.prefix)
                    field("Testo dopo", $rule.suffix)
                    field("Estensione nuova (facoltativa)", $rule.newExtension)
                    Picker("Lettere", selection: $rule.letterCase) { ForEach(BatchRename.Case.allCases) { Text($0.label).tag($0) } }
                        .tint(Color.izetaAccent)
                    Toggle("Numera", isOn: $rule.numbering)
                    if rule.numbering {
                        Stepper("Inizia da \(rule.firstNumber)", value: $rule.firstNumber, in: 0...99_999)
                        Stepper("Cifre: \(rule.digits)", value: $rule.digits, in: 1...8)
                    }
                }
                .glassSection()

                switch plan {
                case .failure(let e): GlassErrorText(message: e.localizedDescription)
                case .success(let list):
                    let changes = list.filter { $0.from.lastPathComponent != $0.to.lastPathComponent }
                    Button(changes.count == 1 ? "Rinomina 1 elemento" : "Rinomina \(changes.count) elementi") { apply(list) }
                        .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                        .disabled(changes.isEmpty)
                    VStack(alignment: .leading, spacing: 10) {
                        GlassSectionHeading(title: "Anteprima", symbol: "eye")
                        ForEach(list.prefix(60), id: \.from) { r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.from.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                                Text(r.to.lastPathComponent).font(.subheadline.weight(.semibold))
                            }
                        }
                        if list.count > 60 { Text("…e altri \(list.count - 60)").font(.caption).foregroundStyle(.secondary) }
                    }
                    .glassSection()
                }
            }
            .navigationTitle("Rinomina \(urls.count) elementi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        GlassTextFieldSurface { TextField(title, text: text).textInputAutocapitalization(.never).autocorrectionDisabled() }
    }

    private func apply(_ list: [(from: URL, to: URL)]) {
        do {
            try BatchRename.perform(list)
            for r in list { library.relocate(from: r.from, to: r.to) }
            library.showToast("Elementi rinominati")
        } catch { library.errorMessage = error.localizedDescription }
        library.refresh()
        dismiss()
    }
}

/// Ricerca avanzata: nome, contenuto, dimensione, data e tipo.
struct SearchSheet: View {
    let folder: URL
    @State private var search = FileSearch()
    @State private var kind: Category = .any
    @State private var minimum = ""
    @State private var maximum = ""
    @State private var extensions = ""
    @State private var since: Period = .any
    @State private var results: [(item: FileItem, line: String?)] = []
    @State private var running: Task<Void, Never>?
    @State private var searched = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library

    enum Category: String, CaseIterable, Identifiable {
        case any = "Tutto", folders = "Cartelle", archives = "Archivi", images = "Immagini", videos = "Video", audio = "Audio",
             documents = "Documenti", text = "Testo e codice", apps = "App"
        var id: String { rawValue }
        var kinds: Set<FileKind>? {
            switch self {
            case .any, .folders: return nil
            case .archives: return [.archive, .disk]
            case .images: return [.image]
            case .videos: return [.video]
            case .audio: return [.audio]
            case .documents: return [.pdf, .document, .spreadsheet, .presentation, .ebook]
            case .text: return [.text, .code, .markdown, .json, .csv, .plist, .web]
            case .apps: return [.app]
            }
        }
    }

    enum Period: Int, CaseIterable, Identifiable {
        case any = 0, day = 1, week = 7, month = 30, year = 365
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .any: return "Qualsiasi data"
            case .day: return "Ultime 24 ore"
            case .week: return "Ultimi 7 giorni"
            case .month: return "Ultimi 30 giorni"
            case .year: return "Ultimo anno"
            }
        }
    }

    var body: some View {
        NavigationStack {
            GlassList {
                VStack(alignment: .leading, spacing: 12) {
                    GlassSectionHeading(title: "Cerca in «\(folder.lastPathComponent == "Documents" ? "iZeta" : folder.lastPathComponent)»",
                                        subtitle: "Comprese le sottocartelle.", symbol: "magnifyingglass")
                    field("Nome", $search.name)
                    field("Testo contenuto nei file", $search.content)
                    HStack {
                        field("Da (MB)", $minimum).keyboardType(.decimalPad)
                        field("A (MB)", $maximum).keyboardType(.decimalPad)
                    }
                    field("Estensioni, per esempio: txt, log", $extensions)
                    Picker("Tipo", selection: $kind) { ForEach(Category.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Modificati", selection: $since) { ForEach(Period.allCases) { Text($0.label).tag($0) } }
                    Toggle("Espressione regolare", isOn: $search.useRegex)
                    Toggle("Maiuscole e minuscole diverse", isOn: $search.matchCase)
                    Toggle("Anche file nascosti", isOn: $search.includeHidden)
                    Button { running == nil ? start() : stop() } label: {
                        if running == nil { Label("Cerca", systemImage: "magnifyingglass") }
                        else { HStack { ProgressView(); Text("Interrompi (\(results.count) trovati)") } }
                    }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                }
                .tint(Color.izetaAccent)
                .glassSection()
                .glassListRow()

                if let failure { GlassErrorText(message: failure).glassListRow() }
                if searched && results.isEmpty && running == nil && failure == nil {
                    GlassEmptyState(symbol: "magnifyingglass", title: "Nessun risultato", message: "Prova con criteri meno stretti.").glassListRow()
                }
                ForEach(results, id: \.item.id) { r in
                    Button {
                        dismiss()
                        library.pendingOpen = r.item.url
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            FileRow(item: r.item)
                            Text(r.line ?? Workspace.displayPath(r.item.url.deletingLastPathComponent()))
                                .font(r.line == nil ? .caption : .system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary).lineLimit(2).padding(.horizontal, 14)
                        }
                    }
                    .buttonStyle(.plain)
                    .glassListRow(top: 4, bottom: 4)
                }
            }
            .navigationTitle("Cerca")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } } }
        }
        .onDisappear { running?.cancel() }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        GlassTextFieldSurface { TextField(title, text: text).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit { start() } }
    }

    private func stop() {
        running?.cancel()
        running = nil
    }

    private func start() {
        stop()
        var s = search
        func bytes(_ t: String) -> Int64? { Double(t.replacingOccurrences(of: ",", with: ".")).map { Int64(min(max($0, 0), 1e12) * 1_000_000) } }
        s.minSize = bytes(minimum)
        s.maxSize = bytes(maximum)
        s.extensions = Set(extensions.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        s.foldersOnly = kind == .folders
        s.filesOnly = kind != .folders && kind != .any
        s.modifiedAfter = since == .any ? nil : Date().addingTimeInterval(-Double(since.rawValue) * 86_400)
        failure = nil
        results = []
        guard !s.isEmpty else { failure = "Indica almeno un criterio."; return }
        searched = true
        let query = s, kinds = kind.kinds, root = folder
        running = Task {
            let work = Task.detached(priority: .userInitiated) {
                try query.run(in: root, accept: { u in kinds.map { $0.contains(FileKind.of(u)) } ?? true }, isCancelled: { Task.isCancelled }) { m in
                    let item = FileItem.load(m.url)
                    Task { @MainActor in if running != nil { results.append((item, m.line)) } }
                }
            }
            do {
                try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            if !Task.isCancelled { running = nil }
        }
    }
}

/// Spazio occupato da ogni elemento di una cartella, con i file più grandi.
struct DiskUsageView: View {
    let folder: URL
    @State private var nodes: [DiskUsageNode]?
    @State private var largest: [DiskUsageNode] = []
    @State private var confirm: URL?
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings

    private var total: Int64 { nodes?.reduce(0) { $0 + $1.bytes } ?? 0 }

    var body: some View {
        GlassList {
            if let nodes {
                GlassSectionHeading(title: total.byteString, subtitle: "\(nodes.reduce(0) { $0 + $1.files }) file in «\(Workspace.displayPath(folder))»",
                                    symbol: "chart.pie.fill")
                    .glassSection().glassListRow()
                ForEach(nodes) { n in
                    if n.isDirectory {
                        row(n).background { NavigationLink { DiskUsageView(folder: n.url) } label: { EmptyView() }.opacity(0) }
                            .modifier(UsageRowActions(open: { library.pendingOpen = n.url }, delete: { confirm = n.url }))
                    } else {
                        row(n).modifier(UsageRowActions(open: { library.pendingOpen = n.url }, delete: { confirm = n.url }))
                    }
                }
                if !largest.isEmpty {
                    GlassListHeader(title: "File più grandi", count: largest.count, symbol: "arrow.up.right").glassListRow()
                    ForEach(largest) { n in
                        row(n, showPath: true).modifier(UsageRowActions(open: { library.pendingOpen = n.url }, delete: { confirm = n.url }))
                    }
                }
            } else {
                HStack { Spacer(); ProgressView("Calcolo in corso…"); Spacer() }.padding(.top, 60).glassListRow()
            }
        }
        .navigationTitle("Spazio occupato")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: library.revision) { await load() }
        .confirmationDialog("Eliminare «\(confirm?.lastPathComponent ?? "")»?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible) {
            Button(settings.useTrash ? "Sposta nel Cestino" : "Elimina definitivamente", role: .destructive) {
                if let u = confirm { deleteItems([u], library: library, settings: settings) }
            }
        }
    }

    private func row(_ n: DiskUsageNode, showPath: Bool = false) -> some View {
        HStack(spacing: 12) {
            FileThumbnail(url: n.url, kind: FileKind.of(n.url, isDirectory: n.isDirectory), size: 34)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(n.url.lastPathComponent).font(.system(.subheadline, design: .rounded, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(n.bytes.byteString).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if showPath {
                    Text(Workspace.displayPath(n.url.deletingLastPathComponent())).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                ProgressView(value: Double(n.bytes), total: Double(max(1, max(total, n.bytes)))).tint(Color.izetaAccent)
            }
        }
        .glassRow()
        .glassListRow(top: 4, bottom: 4)
    }

    private func load() async {
        let root = folder
        let work = Task.detached(priority: .userInitiated) {
            (DiskUsageNode.children(of: root, isCancelled: { Task.isCancelled }),
             DiskUsageNode.largestFiles(in: root, count: 20, isCancelled: { Task.isCancelled }))
        }
        let r = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        nodes = r.0
        largest = r.1
    }
}

private struct UsageRowActions: ViewModifier {
    let open: () -> Void
    let delete: () -> Void

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing) {
                Button(role: .destructive, action: delete) { Label("Elimina", systemImage: "trash") }
                Button(action: open) { Label("Apri", systemImage: "folder") }.tint(.blue)
            }
            .contextMenu {
                Button(action: open) { Label("Apri nella libreria", systemImage: "folder") }
                Button(role: .destructive, action: delete) { Label("Elimina", systemImage: "trash") }
            }
    }
}

/// Scelta e ordine dei pulsanti della barra dei comandi.
struct BarCustomizeView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        List {
            Section {
                Toggle("Mostra la barra", isOn: $s.showBar)
            }
            Section("Nella barra (al massimo 6)") {
                ForEach(s.barActions) { a in Label(a.label, systemImage: a.symbol) }
                    .onMove { s.barActions.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { s.barActions.remove(atOffsets: $0) }
            }
            Section("Disponibili") {
                ForEach(BarAction.allCases.filter { !s.barActions.contains($0) }) { a in
                    Button { s.barActions.append(a) } label: {
                        HStack { Label(a.label, systemImage: a.symbol); Spacer(); Image(systemName: "plus.circle.fill").foregroundStyle(.green) }
                    }
                    .disabled(s.barActions.count >= 6)
                }
            }
            Section { Button("Ripristina") { s.barActions = BarAction.standard } }
        }
        .environment(\.editMode, .constant(.active))
        .tint(Color.izetaAccent)
        .scrollContentBackground(.hidden)
        .background { AppGlassBackground() }
        .navigationTitle("Barra dei comandi")
        .navigationBarTitleDisplayMode(.inline)
    }
}
