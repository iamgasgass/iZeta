import SwiftUI

/// Archivio aperto: lettore, password e opzioni condivisi tra i livelli di cartelle.
@MainActor
@Observable
final class ArchiveSession {
    let url: URL
    var reader: ArchiveReader?
    var password: String?
    var error: String?
    var needsHeaderPassword = false
    var encoding: String.Encoding?
    var hideJunk = true
    private var children: [String: [ArchiveEntry]] = [:]

    init(url: URL) { self.url = url }

    func load(password: String? = nil) async {
        error = nil
        let u = url, enc = encoding
        do {
            let r = try await Task.detached { try ArchiveService.open(u, password: password, encoding: enc) }.value
            reader = r
            children = [:]
            needsHeaderPassword = false
            if let password { self.password = password }
        } catch ArchiveError.passwordRequired {
            needsHeaderPassword = true
        } catch ArchiveError.wrongPassword {
            needsHeaderPassword = true
            self.error = "Password errata."
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Figli diretti di una cartella dell'archivio (con le cartelle implicite).
    func items(in folder: String) -> [ArchiveEntry] {
        if let c = children[folder] { return c }
        guard let reader else { return [] }
        var files: [ArchiveEntry] = []
        var dirs: [String: ArchiveEntry] = [:]
        let prefix = folder.isEmpty ? "" : folder + "/"
        var synthetic = -1
        for e in reader.entries where e.path.hasPrefix(prefix) {
            if hideJunk && ArchiveCreator.isJunkPath(e.path) { continue }
            let rest = e.path.dropFirst(prefix.count)
            guard !rest.isEmpty else { continue }
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[rest.startIndex..<slash])
                if dirs[name] == nil {
                    dirs[name] = ArchiveEntry(id: synthetic, path: prefix + name, isDirectory: true, size: 0)
                    synthetic -= 1
                }
            } else if e.isDirectory {
                dirs[String(rest)] = e
            } else {
                files.append(e)
            }
        }
        let sortedDirs = dirs.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let sortedFiles = files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let all = sortedDirs + sortedFiles
        children[folder] = all
        return all
    }

    func folderStats(_ path: String) -> (files: Int, size: Int64) {
        guard let reader else { return (0, 0) }
        let p = path + "/"
        let list = reader.entries.filter { $0.path.hasPrefix(p) && !$0.isDirectory }
        return (list.count, list.reduce(0) { $0 + max(0, $1.size) })
    }

    /// Estrae una voce nella cache per l'anteprima.
    func previewURL(for entry: ArchiveEntry) async throws -> URL {
        guard let reader else { throw ArchiveError.io("archivio non aperto") }
        let dir = Workspace.previewCache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent(entry.name)
        let pw = password
        try await Task.detached {
            FileManager.default.createFile(atPath: dst.path, contents: nil)
            let h = try FileHandle(forWritingTo: dst)
            defer { try? h.close() }
            try reader.read(entry, password: pw, progress: ArchiveProgress()) { try h.write(contentsOf: $0) }
        }.value
        return dst
    }
}

struct ArchiveView: View {
    let url: URL
    @State private var session: ArchiveSession
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library

    init(url: URL) {
        self.url = url
        _session = State(initialValue: ArchiveSession(url: url))
    }

    var body: some View {
        Group {
            if session.reader != nil {
                ArchiveFolderView(session: session, folder: "")
            } else if session.needsHeaderPassword {
                ArchivePasswordGate(session: session)
            } else if let error = session.error {
                GlassScreen {
                    GlassEmptyState(symbol: "exclamationmark.triangle", title: "Impossibile aprire l'archivio", message: error)
                    NavigationLink("Apri come documento") { FileViewer(url: url, forceQuickLook: true) }
                        .buttonStyle(LiquidGlassButtonStyle())
                }
                .navigationTitle(url.lastPathComponent)
            } else {
                GlassScreen {
                    VStack(spacing: 14) {
                        ProgressView()
                        Text("Lettura dell'archivio…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                }
                .navigationTitle(url.lastPathComponent)
            }
        }
        .task {
            library.noteOpened(url)
            guard session.reader == nil else { return }
            session.hideJunk = settings.hideMacJunkInArchives
            let saved = PasswordVault.load(for: url)
            await session.load(password: saved)
            if let saved, let r = session.reader, r.needsPassword, r.checkPassword(saved) { session.password = saved }
        }
    }
}

private struct ArchivePasswordGate: View {
    let session: ArchiveSession
    @State private var password = ""

    var body: some View {
        GlassScreen {
            GlassSectionHeading(title: "Archivio protetto", subtitle: "Anche l'elenco dei file è cifrato. Inserisci la password.",
                                symbol: "lock.fill")
                .glassSection()
            GlassTextFieldSurface {
                SecureField("Password", text: $password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit { Task { await session.load(password: password) } }
            }
            if let e = session.error { GlassErrorText(message: e) }
            Button("Apri") { Task { await session.load(password: password) } }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .disabled(password.isEmpty)
        }
        .navigationTitle(session.url.lastPathComponent)
    }
}

/// Un livello di cartelle all'interno dell'archivio.
struct ArchiveFolderView: View {
    @Bindable var session: ArchiveSession
    let folder: String
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @State private var query = ""
    @State private var selecting = false
    @State private var selection = Set<Int>()
    @State private var sheet: FileSheet?
    @State private var extractSelection: [ArchiveEntry]?
    @State private var preview: URL?
    @State private var loadingEntry: Int?
    @State private var askPassword = false
    @State private var pendingEntry: ArchiveEntry?
    @State private var passwordInput = ""
    @State private var testResult: String?

    private var items: [ArchiveEntry] {
        if !query.isEmpty, let r = session.reader {
            return r.entries.filter { !$0.isDirectory && $0.path.localizedCaseInsensitiveContains(query) }.prefix(500).map { $0 }
        }
        return session.items(in: folder)
    }

    var body: some View {
        GlassList {
            if folder.isEmpty && query.isEmpty { summary.glassListRow() }
            ForEach(items) { e in
                row(e).glassListRow(top: 4, bottom: 4)
            }
            if items.isEmpty {
                GlassEmptyState(symbol: "tray", title: "Nessun elemento", message: query.isEmpty ? "Questa cartella è vuota." : "Nessun file corrisponde.")
                    .glassListRow()
            }
        }
        .navigationTitle(folder.isEmpty ? session.url.lastPathComponent : (folder as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Cerca nell'archivio")
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .navigationDestination(item: $preview) { u in DestinationView(url: u) }
        .fileSheets($sheet)
        .sheet(item: Binding(get: { extractSelection.map { IdentifiedEntries(entries: $0) } }, set: { extractSelection = $0?.entries })) { sel in
            ExtractSheet(archive: session.url, destinationParent: session.url.deletingLastPathComponent(),
                         selected: sel.entries, preopened: session.reader)
        }
        .alert("Password", isPresented: $askPassword) {
            SecureField("Password dell'archivio", text: $passwordInput)
            Button("OK") {
                if let r = session.reader, r.checkPassword(passwordInput) {
                    session.password = passwordInput
                    if settings.rememberPasswords { PasswordVault.save(passwordInput, for: session.url) }
                    if let e = pendingEntry { open(e) }
                } else {
                    library.errorMessage = ArchiveError.wrongPassword.localizedDescription
                }
            }
            Button("Annulla", role: .cancel) {}
        } message: { Text("Questo file è cifrato.") }
        .alert("Verifica integrità", isPresented: Binding(get: { testResult != nil }, set: { if !$0 { testResult = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(testResult ?? "") }
    }

    private var summary: some View {
        let r = session.reader!
        let packed = (try? session.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let total = max(0, r.totalSize)
        let ratio = total > 0 ? max(0, 100 - Int(Double(packed) / Double(total) * 100)) : 0
        var format = r.format.displayName
        if let w = r as? WrappedReader { format = "\(w.innerFormat.displayName) + \(w.outer.displayName)" }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                FileThumbnail(url: session.url, kind: .archive, size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(format).font(.system(.headline, design: .rounded, weight: .bold))
                    Text("\(r.fileCount) file · \(total.byteString) · compresso \(Int64(packed).byteString)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                if total > 0 { GlassStatusPill(title: "Risparmio \(ratio)%", symbol: "arrow.down.right.and.arrow.up.left") }
                if r.needsPassword {
                    GlassStatusPill(title: session.password == nil ? "Cifrato" : "Sbloccato",
                                    symbol: session.password == nil ? "lock.fill" : "lock.open.fill")
                }
            }
            if let c = r.comment, !c.isEmpty {
                Text(c).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(8)
            }
        }
        .glassSection()
    }

    @ViewBuilder private func row(_ e: ArchiveEntry) -> some View {
        let kind = e.isDirectory ? FileKind.folder : FileKind.of(URL(fileURLWithPath: e.name))
        let content = HStack(spacing: 13) {
            if selecting {
                Image(systemName: selection.contains(e.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selection.contains(e.id) ? Color.izetaAccent : Color.secondary)
            }
            FileThumbnail(url: URL(fileURLWithPath: e.name), kind: kind, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(query.isEmpty ? e.name : e.path)
                        .font(.system(.body, design: .rounded, weight: .semibold))
                        .lineLimit(2).truncationMode(.middle)
                    if e.isEncrypted { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
                }
                Text(detail(e)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if loadingEntry == e.id { ProgressView() } else if !selecting { GlassChevron() }
        }
        .glassRow()

        if e.isDirectory && !selecting {
            NavigationLink { ArchiveFolderView(session: session, folder: e.path) } label: { content }
                .buttonStyle(.plain)
                .contextMenu { entryMenu(e) }
        } else {
            Button {
                if selecting {
                    if selection.contains(e.id) { selection.remove(e.id) } else { selection.insert(e.id) }
                } else {
                    open(e)
                }
            } label: { content }
            .buttonStyle(.plain)
            .contextMenu { entryMenu(e) }
        }
    }

    @ViewBuilder private func entryMenu(_ e: ArchiveEntry) -> some View {
        Button { extractSelection = [e] } label: { Label("Estrai…", systemImage: "arrow.up.bin") }
        if !e.isDirectory {
            Button { open(e) } label: { Label("Apri", systemImage: "eye") }
            Button { Task { await share(e) } } label: { Label("Condividi", systemImage: "square.and.arrow.up") }
        }
    }

    private func detail(_ e: ArchiveEntry) -> String {
        if e.isDirectory {
            let s = session.folderStats(e.path)
            return "\(s.files) file · \(s.size.byteString)"
        }
        var parts: [String] = []
        if e.size >= 0 { parts.append(e.size.byteString) }
        if let c = e.compressedSize, e.size > 0 { parts.append("→ \(c.byteString)") }
        if let m = e.method { parts.append(m) }
        if let d = e.modified { parts.append(d.formatted(date: .numeric, time: .shortened)) }
        return parts.joined(separator: " · ")
    }

    private func open(_ e: ArchiveEntry) {
        if e.isEncrypted && session.password == nil {
            pendingEntry = e
            passwordInput = ""
            askPassword = true
            return
        }
        loadingEntry = e.id
        Task {
            do {
                preview = try await session.previewURL(for: e)
            } catch {
                library.errorMessage = error.localizedDescription
            }
            loadingEntry = nil
        }
    }

    private func share(_ e: ArchiveEntry) async {
        do {
            let u = try await session.previewURL(for: e)
            sheet = .share([u])
        } catch { library.errorMessage = error.localizedDescription }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { selecting.toggle(); selection.removeAll() } label: {
                    Label(selecting ? "Termina selezione" : "Seleziona", systemImage: "checkmark.circle")
                }
                Button { sheet = .extract(session.url, into: session.url.deletingLastPathComponent()) } label: {
                    Label("Estrai tutto…", systemImage: "arrow.up.bin.fill")
                }
                Button(action: runTest) { Label("Verifica integrità", systemImage: "checkmark.shield") }
                Button { sheet = .share([session.url]) } label: { Label("Condividi archivio", systemImage: "square.and.arrow.up") }
                Button { session.hideJunk.toggle(); Task { await session.load(password: session.password) } } label: {
                    Label(session.hideJunk ? "Mostra file di sistema" : "Nascondi file di sistema", systemImage: "eye")
                }
                if session.reader?.format == .zip {
                    Menu {
                        ForEach(EncodingChoice.all, id: \.name) { choice in
                            Button(choice.name) {
                                session.encoding = choice.encoding
                                Task { await session.load(password: session.password) }
                            }
                        }
                    } label: { Label("Codifica dei nomi", systemImage: "character.book.closed") }
                }
            } label: { Image(systemName: "ellipsis.circle") }
        }
    }

    @ViewBuilder private var bottomBar: some View {
        if selecting {
            HStack(spacing: 10) {
                Button("Tutti") { selection = selection.count == items.count ? [] : Set(items.map(\.id)) }
                    .buttonStyle(LiquidGlassButtonStyle())
                Button {
                    let ids = selection
                    let chosen = items.filter { ids.contains($0.id) }
                    extractSelection = chosen
                    selecting = false
                    selection.removeAll()
                } label: { Label("Estrai (\(selection.count))", systemImage: "arrow.up.bin.fill") }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .disabled(selection.isEmpty)
            }
            .padding(.horizontal, 18).padding(.bottom, 8)
        } else if folder.isEmpty {
            Button {
                Extraction.quick(session.url, library: library, settings: settings, sheet: $sheet)
            } label: { Label("Estrai qui", systemImage: "arrow.up.bin.fill") }
            .buttonStyle(LiquidGlassButtonStyle(prominent: true))
            .padding(.horizontal, 18).padding(.bottom, 8)
        }
    }

    private func runTest() {
        guard let reader = session.reader else { return }
        if reader.needsPassword && session.password == nil { askPassword = true; pendingEntry = nil; return }
        let pw = session.password
        Task {
            var message = ""
            _ = await library.run("Verifica di \(session.url.lastPathComponent)", symbol: "checkmark.shield.fill") { progress in
                let problems = try ArchiveService.test(reader, password: pw, progress: progress)
                message = problems.isEmpty
                    ? "Nessun errore: tutti i \(reader.fileCount) file sono integri."
                    : "\(problems.count) file danneggiati:\n" + problems.prefix(8).map { "• \($0.0): \($0.1)" }.joined(separator: "\n")
                return nil
            }
            if !message.isEmpty { testResult = message }
        }
    }
}

private struct IdentifiedEntries: Identifiable {
    let entries: [ArchiveEntry]
    var id: String { entries.map { String($0.id) }.joined(separator: ",") }
}

/// Codifiche per gli ZIP creati su Windows senza nomi UTF-8.
enum EncodingChoice {
    static func cf(_ e: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
    }
    static let all: [(name: String, encoding: String.Encoding?)] = [
        ("Automatica", nil),
        ("UTF-8", .utf8),
        ("DOS (CP437)", ZipReader.cp437),
        ("Europa occidentale (CP850)", cf(.dosLatin1)),
        ("Windows occidentale (1252)", .windowsCP1252),
        ("Europa centrale (1250)", .windowsCP1250),
        ("Cirillico (1251)", .windowsCP1251),
        ("Cirillico DOS (CP866)", cf(.dosRussian)),
        ("Greco (1253)", .windowsCP1253),
        ("Turco (1254)", .windowsCP1254),
        ("Ebraico (1255)", cf(.windowsHebrew)),
        ("Arabo (1256)", cf(.windowsArabic)),
        ("Giapponese (Shift JIS)", .shiftJIS),
        ("Cinese semplificato (GBK)", cf(.GB_18030_2000)),
        ("Cinese tradizionale (Big5)", cf(.big5)),
        ("Coreano (EUC-KR)", cf(.EUC_KR)),
        ("Thai (874)", cf(.dosThai)),
    ]
}
