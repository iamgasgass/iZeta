import SwiftUI
import UniformTypeIdentifiers

// MARK: Elenco dei server

struct ServersView: View {
    @State private var editing: RemoteServer?
    private var store: ServerStore { ServerStore.shared }

    var body: some View {
        GlassList {
            if store.servers.isEmpty {
                GlassEmptyState(symbol: "externaldrive.badge.wifi", title: "Nessun server",
                                message: "Aggiungi un computer, un NAS o un server SMB, SFTP, FTP, FTPS o WebDAV.").glassListRow()
            }
            ForEach(store.servers) { s in
                NavigationLink { RemoteRootView(server: s) } label: {
                    HStack(spacing: 13) {
                        GlassIconBadge(symbol: s.kind.symbol)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.title).font(.system(.body, design: .rounded, weight: .semibold))
                            Text("\(s.kind.shortLabel) · \(s.user.isEmpty ? "" : s.user + "@")\(s.host)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        GlassChevron()
                    }
                    .glassRow()
                }
                .navigationLinkIndicatorVisibility(.hidden)
                .glassListRow(top: 4, bottom: 4)
                .contextMenu {
                    Button { editing = s } label: { Label("Modifica", systemImage: "pencil") }
                    Button(role: .destructive) { store.remove(s) } label: { Label("Elimina", systemImage: "trash") }
                }
                .swipeActions {
                    Button(role: .destructive) { store.remove(s) } label: { Label("Elimina", systemImage: "trash") }
                    Button { editing = s } label: { Label("Modifica", systemImage: "pencil") }.tint(Color.izetaAccent)
                }
            }
            .onMove { store.move(from: $0, to: $1) }
        }
        .navigationTitle("Server")
        .toolbar { Button { editing = RemoteServer() } label: { Image(systemName: "plus") }.accessibilityLabel("Aggiungi server") }
        .sheet(item: $editing) { ServerEditSheet(server: $0) }
    }
}

struct ServerEditSheet: View {
    @State var server: RemoteServer
    @State private var password = ""
    @State private var key = ""
    @State private var port = ""
    @State private var testing = false
    @State private var outcome: (ok: Bool, text: String)?
    @State private var importing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GlassScreen {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Tipo", selection: $server.kind) { ForEach(RemoteServer.Kind.allCases) { Text($0.label).tag($0) } }.tint(Color.izetaAccent)
                    field("Indirizzo", "192.168.1.10 oppure nas.local", $server.host, .URL)
                    field("Porta", String(server.kind.defaultPort), $port, .numberPad)
                    field("Nome (facoltativo)", server.host.isEmpty ? "NAS di casa" : server.host, $server.name, .default)
                    field(server.kind == .smb ? "Condivisione e cartella iniziale (facoltative)" : "Cartella iniziale (facoltativa)",
                          server.kind == .smb ? "Documenti/Lavoro" : "/percorso", $server.path, .default)
                }
                .glassSection()

                VStack(alignment: .leading, spacing: 12) {
                    field(server.kind == .smb ? "Utente (vuoto = ospite)" : "Utente", server.kind == .smb ? "utente oppure DOMINIO\\utente" : "utente", $server.user, .default)
                    if server.kind == .sftp { Toggle("Accedi con una chiave privata", isOn: $server.usesPrivateKey) }
                    if server.kind == .sftp && server.usesPrivateKey {
                        GlassFieldLabel("Chiave privata OpenSSH (Ed25519 consigliata)")
                        GlassTextFieldSurface {
                            TextField("-----BEGIN OPENSSH PRIVATE KEY-----", text: $key, axis: .vertical).lineLimit(3...6)
                                .font(.system(.caption, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        Button("Importa da un file") { importing = true }
                    }
                    GlassFieldLabel(server.usesPrivateKey && server.kind == .sftp ? "Frase della chiave (se presente)" : "Password")
                    GlassTextFieldSurface { SecureField("Password", text: $password).textContentType(.password) }
                    if [.ftp, .ftps].contains(server.kind) {
                        Picker("Codifica dei nomi", selection: $server.encoding) { ForEach(FileNameEncoding.allCases) { Text($0.label).tag($0) } }.tint(Color.izetaAccent)
                    }
                    if [.ftps, .webdavs].contains(server.kind) {
                        Toggle("Accetta certificati non riconosciuti", isOn: $server.allowsUntrustedCertificate)
                        if server.allowsUntrustedCertificate {
                            Text("Usalo solo per un tuo server con certificato proprio: iZeta non può verificarne l'identità.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if server.kind.isPlaintext {
                        Label("Password e file viaggiano senza cifratura: usalo solo su una rete fidata.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    if server.kind == .sftp, server.hostKey != nil {
                        Button("Dimentica la chiave del server", role: .destructive) { server.hostKey = nil }.font(.subheadline)
                    }
                }
                .glassSection()

                if let outcome {
                    if outcome.ok { GlassStatusPill(title: outcome.text, symbol: "checkmark.circle") } else { GlassErrorText(message: outcome.text) }
                }
                Button { Task { await test() } } label: { if testing { ProgressView() } else { Text("Prova il collegamento") } }
                    .buttonStyle(LiquidGlassButtonStyle()).disabled(server.host.isEmpty || testing)
                Button("Salva") { commit(); dismiss() }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true)).disabled(server.host.isEmpty)
            }
            .navigationTitle("Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { r in
                guard case .success(let u) = r else { return }
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                if let s = try? String(contentsOf: u, encoding: .utf8), s.utf8.count < 100_000 { key = s }
            }
        }
        .onAppear {
            password = ServerStore.password(of: server)
            key = ServerStore.privateKey(of: server)
            port = server.port.map(String.init) ?? ""
        }
        .onChange(of: server.host) { _, h in if h.contains("://") { parse(h) } }
        .onChange(of: server.kind) { _, _ in outcome = nil }
    }

    private func field(_ title: String, _ hint: String, _ text: Binding<String>, _ keyboard: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            GlassFieldLabel(title)
            GlassTextFieldSurface { TextField(hint, text: text).keyboardType(keyboard).textInputAutocapitalization(.never).autocorrectionDisabled() }
        }
    }

    /// Accetta anche un indirizzo completo, come smb://utente@nas/Condivisione.
    private func parse(_ text: String) {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespaces)), let host = c.host, !host.isEmpty else { return }
        switch c.scheme?.lowercased() {
        case "http", "dav": server.kind = .webdav
        case "https", "davs": server.kind = .webdavs
        case "ssh": server.kind = .sftp
        case let s?: if let k = RemoteServer.Kind(rawValue: s) { server.kind = k }
        default: break
        }
        server.host = host
        if let p = c.port { port = String(p) }
        if let u = c.user { server.user = u }
        if c.path.count > 1 { server.path = c.path }
    }

    private func cleaned() -> RemoteServer {
        var s = server
        s.host = s.host.trimmingCharacters(in: .whitespaces)
        s.path = s.path.trimmingCharacters(in: .whitespaces)
        s.port = Int(port).flatMap { (1...65535).contains($0) ? $0 : nil }
        // un altro indirizzo è un altro server: la chiave va confermata di nuovo
        if let old = ServerStore.shared.servers.first(where: { $0.id == s.id }), old.host != s.host || old.effectivePort != s.effectivePort { s.hostKey = nil }
        return s
    }

    private func commit() {
        let s = cleaned()
        ServerStore.setSecrets(password, s.kind == .sftp && s.usesPrivateKey ? key : "", for: s)
        ServerStore.shared.save(s)
    }

    private func test() async {
        testing = true
        outcome = nil
        defer { testing = false }
        let s = cleaned()
        do {
            let fs: RemoteFileSystem
            switch s.kind {
            case .smb: fs = SMBFileSystem(server: s, password: password)
            case .sftp: fs = SFTPFileSystem(server: s, secret: password, privateKey: key)
            case .ftp, .ftps: fs = FTPClient(server: s, password: password)
            case .webdav, .webdavs: fs = try WebDAVClient(server: s, password: password)
            }
            try await fs.connect()
            await fs.disconnect()
            outcome = (true, "Collegamento riuscito")
        } catch RemoteError.untrustedHostKey(let f, let known) {
            outcome = known ? (false, "La chiave del server è cambiata. Nuova impronta: \(f)")
                : (true, "Il server risponde. La chiave andrà confermata alla prima apertura.")
        } catch { outcome = (false, error.localizedDescription) }
    }
}

// MARK: Navigazione nel server

struct RemoteRootView: View {
    @State private var session: RemoteSession

    init(server: RemoteServer) { _session = State(initialValue: RemoteSession(server)) }

    var body: some View {
        Group {
            if let root = session.root {
                RemoteFolderView(session: session, path: root, isRoot: true)
            } else {
                GlassScreen {
                    if let f = session.failure {
                        GlassErrorText(message: f)
                        Button("Riprova") { Task { await session.connect() } }.buttonStyle(LiquidGlassButtonStyle(prominent: true))
                    } else {
                        ProgressView("Collegamento a \(session.server.title)…").frame(maxWidth: .infinity).padding(40)
                    }
                }
                .navigationTitle(session.server.title)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task { if session.root == nil { await session.connect() } }
        .alert(session.pendingKey?.known == true ? "L'identità del server è cambiata" : "Server non ancora riconosciuto",
               isPresented: Binding(get: { session.pendingKey != nil }, set: { if !$0 { session.pendingKey = nil } }), presenting: session.pendingKey) { k in
            Button(k.known ? "Fidati della nuova chiave" : "Fidati e collegati", role: k.known ? .destructive : nil) {
                session.pendingKey = k
                Task { await session.trustPendingKey() }
            }
            Button("Annulla", role: .cancel) { session.failure = "Collegamento annullato." }
        } message: { k in
            Text((k.known ? "Se il server non è stato reinstallato, qualcuno potrebbe intercettare il collegamento.\n\n" : "Confronta l'impronta della chiave con quella del server.\n\n") + k.fingerprint)
        }
    }
}

private struct RemoteFolderView: View {
    let session: RemoteSession
    let path: String
    var isRoot = false
    @State private var entries: [RemoteEntry]?
    @State private var failure: String?
    @State private var query = ""
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var preview: URL?
    @State private var importing = false
    @State private var naming: Naming?
    @State private var name = ""
    @State private var deleting: [RemoteEntry]?
    @State private var replacing: [URL]?
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings

    private enum Naming { case folder, rename(RemoteEntry) }

    /// La radice di un server SMB contiene le condivisioni: lì non si può scrivere.
    private var isShareList: Bool { session.server.kind == .smb && path == "/" }

    private var shown: [RemoteEntry] {
        (entries ?? []).filter { (settings.showHiddenFiles || !$0.name.hasPrefix(".")) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
            .sorted { a, b in
                if settings.foldersFirst, a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    var body: some View {
        GlassList {
            if let failure {
                GlassErrorText(message: failure).glassListRow()
                Button("Riprova") { Task { await load() } }.buttonStyle(LiquidGlassButtonStyle()).glassListRow()
            } else if entries == nil {
                ProgressView().frame(maxWidth: .infinity).glassListRow()
            } else if shown.isEmpty {
                GlassEmptyState(symbol: "folder", title: query.isEmpty ? "Cartella vuota" : "Nessun risultato", message: "").glassListRow()
            }
            ForEach(shown) { e in
                Group {
                    if selecting {
                        Button { if selection.remove(e.id) == nil { selection.insert(e.id) } } label: {
                            HStack {
                                Image(systemName: selection.contains(e.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.izetaAccent)
                                row(e)
                            }
                        }
                        .buttonStyle(.plain)
                    } else if e.isDirectory {
                        NavigationLink { RemoteFolderView(session: session, path: e.path) } label: { row(e) }
                            .navigationLinkIndicatorVisibility(.hidden)
                    } else {
                        Button { open(e) } label: { row(e) }.buttonStyle(.plain)
                    }
                }
                .glassListRow(top: 4, bottom: 4)
                .contextMenu { if !selecting { menu(e) } }
                .swipeActions {
                    if !isShareList { Button(role: .destructive) { deleting = [e] } label: { Label("Elimina", systemImage: "trash") } }
                    Button { download([e]) } label: { Label("Scarica", systemImage: "arrow.down.circle") }.tint(Color.izetaAccent)
                }
            }
        }
        .navigationTitle(isRoot ? session.server.title : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Cerca in questa cartella")
        .refreshable { await load() }
        .toolbar { toolbar }
        .navigationDestination(item: $preview) { DestinationView(url: $0) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { upload(urls) }
        }
        .alert({ if case .rename = naming { return "Rinomina" }; return "Nuova cartella" }(), isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Nome", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("OK") { if let n = naming { apply(n) } }
            Button("Annulla", role: .cancel) {}
        }
        .confirmationDialog(deleting?.count == 1 ? "Eliminare «\(deleting?.first?.name ?? "")» dal server?" : "Eliminare \(deleting?.count ?? 0) elementi dal server?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Elimina definitivamente", role: .destructive) { if let d = deleting { delete(d) } }
        }
        .confirmationDialog("Sul server ci sono già elementi con lo stesso nome. Sostituirli? Le cartelle vengono unite.",
                            isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }), titleVisibility: .visible) {
            Button("Sostituisci", role: .destructive) { if let r = replacing { upload(r, replace: true) } }
        }
        .task { if entries == nil { await load() } }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                Button("Fine") { selecting = false; selection = [] }
            } else {
                Menu {
                    Button { selecting = true } label: { Label("Seleziona", systemImage: "checkmark.circle") }
                    if !isShareList {
                        Button { name = ""; naming = .folder } label: { Label("Nuova cartella", systemImage: "folder.badge.plus") }
                        Button { importing = true } label: { Label("Carica file…", systemImage: "arrow.up.circle") }
                        if let c = library.clipboard, !c.urls.isEmpty {
                            Button { upload(c.urls) } label: { Label("Carica dagli Appunti (\(c.urls.count))", systemImage: "doc.on.clipboard") }
                        }
                    }
                    Button { Task { await load() } } label: { Label("Aggiorna", systemImage: "arrow.clockwise") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        if selecting {
            ToolbarItemGroup(placement: .bottomBar) {
                let chosen = shown.filter { selection.contains($0.id) }
                Button { selection = selection.count == shown.count ? [] : Set(shown.map(\.id)) } label: { Text(selection.count == shown.count ? "Nessuno" : "Tutti") }
                Spacer()
                Button { download(chosen) } label: { Label("Scarica", systemImage: "arrow.down.circle") }.disabled(chosen.isEmpty)
                Spacer()
                Button(role: .destructive) { deleting = chosen } label: { Label("Elimina", systemImage: "trash") }.disabled(chosen.isEmpty || isShareList)
            }
        }
    }

    @ViewBuilder private func menu(_ e: RemoteEntry) -> some View {
        Button { download([e]) } label: { Label("Scarica in iZeta", systemImage: "arrow.down.circle") }
        if !isShareList {
            Button { name = e.name; naming = .rename(e) } label: { Label("Rinomina", systemImage: "pencil") }
            Button { UIPasteboard.general.string = e.path } label: { Label("Copia percorso", systemImage: "doc.on.doc") }
            Button(role: .destructive) { deleting = [e] } label: { Label("Elimina", systemImage: "trash") }
        }
    }

    private func row(_ e: RemoteEntry) -> some View {
        let kind = FileKind.of(URL(fileURLWithPath: e.path), isDirectory: e.isDirectory)
        return HStack(spacing: 13) {
            GlassIconBadge(symbol: isShareList ? "externaldrive" : kind.symbol, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).font(.system(.body, design: .rounded, weight: .semibold)).lineLimit(2)
                Text([e.isSymlink ? "Collegamento" : nil, e.isDirectory ? nil : e.size.byteString,
                      e.modified?.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if e.isDirectory && !selecting { GlassChevron() }
        }
        .glassRow()
    }

    private func load() async {
        guard let fs = session.files else { return }
        failure = nil
        do { entries = try await fs.list(path) } catch { failure = error.localizedDescription }
    }

    private func open(_ e: RemoteEntry) {
        guard let fs = session.files else { return }
        Task {
            let folder = Workspace.previewCache.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let box = ResultBox()
            let ok = await library.runAsync("Apertura", symbol: "arrow.down.circle") { p in
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                box.url = try await fs.downloadTree(e, into: folder, progress: p)
                return nil
            }
            if ok { preview = box.url }
        }
    }

    private func download(_ list: [RemoteEntry]) {
        guard let fs = session.files else { return }
        Task {
            let ok = await library.runAsync("Scaricamento", symbol: "arrow.down.circle.fill") { p in
                try FileManager.default.createDirectory(at: DownloadCenter.folder, withIntermediateDirectories: true)
                for (i, e) in list.enumerated() {
                    let n = Double(list.count)
                    _ = try await fs.downloadTree(e, into: DownloadCenter.folder, progress: p.portion(Double(i) / n, Double(i + 1) / n))
                }
                return "Salvato in «Download»"
            }
            if ok { selecting = false; selection = [] }
        }
    }

    private func upload(_ urls: [URL], replace: Bool = false) {
        guard let fs = session.files, !urls.isEmpty else { return }
        let present = Set((entries ?? []).map { $0.name.precomposedStringWithCanonicalMapping.lowercased() })
        if !replace, urls.contains(where: { present.contains($0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()) }) { replacing = urls; return }
        let dir = path
        Task {
            // i file scelti dall'app File restano accessibili solo tra start e stop
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            _ = await library.runAsync("Caricamento", symbol: "arrow.up.circle.fill") { p in
                for (i, u) in urls.enumerated() {
                    let n = Double(urls.count)
                    try await fs.uploadTree(u, into: dir, progress: p.portion(Double(i) / n, Double(i + 1) / n))
                }
                return urls.count == 1 ? "Caricato 1 elemento" : "Caricati \(urls.count) elementi"
            }
            await load()
        }
    }

    private func delete(_ list: [RemoteEntry]) {
        guard let fs = session.files else { return }
        Task {
            _ = await library.runAsync("Eliminazione", symbol: "trash.fill") { p in
                for (i, e) in list.enumerated() {
                    let n = Double(list.count)
                    try await fs.removeTree(e, progress: p.portion(Double(i) / n, Double(i + 1) / n))
                }
                return list.count == 1 ? "Eliminato 1 elemento" : "Eliminati \(list.count) elementi"
            }
            selecting = false
            selection = []
            await load()
        }
    }

    private func apply(_ n: Naming) {
        guard let fs = session.files else { return }
        let new = name.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, new != ".", new != "..", !new.contains("/") else { library.showToast("Nome non valido"); return }
        let taken = (entries ?? []).contains { $0.name == new }
        Task {
            do {
                if case .rename(let e) = n {
                    if e.name == new { return }
                    if taken { throw RemoteError.server("Esiste già un elemento con questo nome.") }
                    try await fs.rename(e.path, to: RemotePath.join(path, new))
                } else {
                    if taken { throw RemoteError.server("Esiste già un elemento con questo nome.") }
                    try await fs.makeDirectory(RemotePath.join(path, new))
                }
            } catch { library.errorMessage = error.localizedDescription }
            await load()
        }
    }
}

/// Porta fuori un risultato da un lavoro in background.
private final class ResultBox: @unchecked Sendable { var url: URL? }

// MARK: Scaricamenti

struct DownloadsView: View {
    @State private var address = ""
    @State private var opened: URL?
    @Environment(LibraryStore.self) private var library
    private var center: DownloadCenter { DownloadCenter.shared }

    var body: some View {
        GlassList {
            VStack(alignment: .leading, spacing: 12) {
                GlassSectionHeading(title: "Scarica dal web", subtitle: "I file arrivano nella cartella «Download». Tieni l'app aperta fino al termine.", symbol: "arrow.down.circle")
                GlassTextFieldSurface {
                    TextField("https://…", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit(start)
                }
                HStack {
                    PasteButton(payloadType: String.self) { s in if let t = s.first { Task { @MainActor in address = t } } }.labelStyle(.titleAndIcon)
                    Button("Scarica", action: start).buttonStyle(LiquidGlassButtonStyle(prominent: true)).disabled(DownloadCenter.url(from: address) == nil)
                }
            }
            .glassSection()
            .glassListRow()

            ForEach(center.items) { i in
                row(i).glassListRow(top: 4, bottom: 4)
                    .swipeActions { Button(role: .destructive) { center.remove(i.id) } label: { Label("Togli", systemImage: "xmark") } }
            }
        }
        .navigationTitle("Scaricamenti")
        .toolbar {
            if center.items.contains(where: { $0.state == .done }) { Button("Pulisci") { center.clearFinished() } }
        }
        .navigationDestination(item: $opened) { DestinationView(url: $0) }
        .onChange(of: center.completed) { _, _ in library.refresh() }
    }

    private func start() {
        guard let u = DownloadCenter.url(from: address) else { return }
        center.start(u)
        address = ""
    }

    private func row(_ i: DownloadCenter.Item) -> some View {
        HStack(spacing: 13) {
            GlassIconBadge(symbol: i.state == .done ? "checkmark" : FileKind.of(URL(fileURLWithPath: "/" + i.name), isDirectory: false).symbol, size: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text(i.name).font(.system(.subheadline, design: .rounded, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                switch i.state {
                case .running, .paused:
                    if i.total > 0 { ProgressView(value: min(1, Double(i.received) / Double(i.total))) }
                    Text((i.state == .paused ? "In pausa · " : "") + i.received.byteString + (i.total > 0 ? " di \(i.total.byteString)" : "")).font(.caption).foregroundStyle(.secondary)
                case .done: Text(i.received.byteString).font(.caption).foregroundStyle(.secondary)
                case .failed(let e): Text(e).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer(minLength: 0)
            switch i.state {
            case .running: Button { center.pause(i.id) } label: { Image(systemName: "pause.circle").font(.title2) }.accessibilityLabel("Pausa")
            case .paused, .failed: Button { center.resume(i.id) } label: { Image(systemName: "arrow.clockwise.circle").font(.title2) }.accessibilityLabel("Riprendi")
            case .done: Button("Apri") { opened = i.file }
            }
        }
        .buttonStyle(.borderless)
        .glassRow()
    }
}
