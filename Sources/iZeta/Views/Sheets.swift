import SwiftUI
import CryptoKit

/// Crea un archivio dagli elementi scelti, oppure converte un archivio in un altro formato.
struct CompressSheet: View {
    let sources: [URL]
    let destinationFolder: URL
    /// Il solo elemento di `sources` è un archivio da convertire.
    var converting = false
    var sourcePassword: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @State private var name = ""
    @State private var openPassword = ""
    @State private var volumeSize: Int64 = 0
    @State private var separate = false
    @State private var format: CreateFormat = .zip
    @State private var store = false
    @State private var usePassword = false
    @State private var password = ""
    @State private var confirm = ""
    @State private var reveal = false
    @State private var encryption: ZipWriter.Encryption = .aes256
    @State private var excludeJunk = true
    @State private var deleteSources = false
    @State private var comment = ""
    @State private var level: CompressionLevel = .normal
    @State private var encryptNames = true

    private var singleFile: Bool {
        !converting && sources.count == 1 && (try? sources[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true
    }
    private var formats: [CreateFormat] { CreateFormat.allCases.filter { !$0.singleFileOnly || singleFile } }
    private var canSeparate: Bool { sources.count > 1 }
    private var passwordOK: Bool { !usePassword || (!password.isEmpty && password == confirm) }

    var body: some View {
        NavigationStack {
            GlassScreen {
                GlassSectionHeading(title: sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) elementi",
                                    subtitle: "Dimensione totale: \(totalSize.byteString)", symbol: "archivebox.fill")
                    .glassSection()

                if converting {
                    VStack(alignment: .leading, spacing: 10) {
                        GlassFieldLabel("Password dell'archivio originale (se serve)")
                        GlassTextFieldSurface {
                            SecureField("Password", text: $openPassword).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                    .glassSection()
                }

                VStack(alignment: .leading, spacing: 12) {
                    if canSeparate { Toggle("Un archivio per ogni elemento", isOn: $separate.animation()) }
                    if !separate {
                        GlassFieldLabel("Nome dell'archivio")
                        GlassTextFieldSurface {
                            HStack {
                                TextField("Nome", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                                Text("." + format.fileExtension).foregroundStyle(.secondary)
                            }
                        }
                    }
                    GlassFieldLabel("Formato")
                    Picker("Formato", selection: $format) {
                        ForEach(formats) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .tint(Color.izetaAccent)
                    .glassInset()
                    Text(format.summary).font(.footnote).foregroundStyle(.secondary)
                }
                .glassSection()

                if format.supportsLevel || format.supportsPassword {
                    VStack(alignment: .leading, spacing: 12) {
                        if format.supportsLevel && !(format == .zip && store) {
                            GlassFieldLabel("Compressione")
                            Picker("Compressione", selection: $level) {
                                ForEach(CompressionLevel.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                        if format == .zip {
                            Toggle("Senza compressione (più veloce)", isOn: $store.animation())
                        }
                        if format.supportsPassword {
                            Toggle("Proteggi con password", isOn: $usePassword.animation())
                        }
                        if usePassword {
                            GlassTextFieldSurface {
                                HStack {
                                    Group {
                                        if reveal { TextField("Password", text: $password) } else { SecureField("Password", text: $password) }
                                    }
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                    Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                                        .buttonStyle(.plain).foregroundStyle(.secondary)
                                }
                            }
                            GlassTextFieldSurface {
                                SecureField("Conferma password", text: $confirm)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                            HStack(spacing: 10) {
                                Button {
                                    password = PasswordGenerator.make()
                                    confirm = password
                                    reveal = true
                                } label: { Label("Genera", systemImage: "key.fill") }
                                .buttonStyle(LiquidGlassButtonStyle())
                                Button {
                                    UIPasteboard.general.string = password
                                    library.showToast("Password copiata")
                                } label: { Label("Copia", systemImage: "doc.on.doc") }
                                .buttonStyle(LiquidGlassButtonStyle())
                                .disabled(password.isEmpty)
                            }
                            if !confirm.isEmpty && password != confirm {
                                Text("Le password non coincidono.").font(.footnote).foregroundStyle(.red)
                            }
                            if format == .sevenZip {
                                Toggle("Cifra anche i nomi dei file", isOn: $encryptNames)
                                Text(encryptNames
                                     ? "AES-256: senza password non si vede nemmeno l'elenco dei file. Si apre con iZeta, 7-Zip, Keka e WinRAR."
                                     : "AES-256 sul contenuto; i nomi dei file restano visibili.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else {
                                Picker("Cifratura", selection: $encryption) {
                                    ForEach(ZipWriter.Encryption.allCases) { Text($0.label).tag($0) }
                                }
                                .pickerStyle(.segmented)
                                Text(encryption == .aes256
                                     ? "AES-256: sicura; si apre con iZeta, 7-Zip, WinRAR, Keka e l'app File di iOS."
                                     : "ZipCrypto: compatibile con qualsiasi programma, ma poco sicura.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if format == .zip {
                            GlassFieldLabel("Commento (facoltativo)")
                            GlassTextFieldSurface { TextField("Commento dell'archivio", text: $comment) }
                        }
                    }
                    .glassSection()
                }

                VStack(alignment: .leading, spacing: 12) {
                    VolumeSizePicker(title: "Dividi in parti", allowsNone: true, bytes: $volumeSize)
                    Toggle("Escludi file di sistema (.DS_Store, __MACOSX…)", isOn: $excludeJunk)
                    Toggle(converting ? "Elimina l'archivio originale dopo la conversione" : "Elimina gli originali dopo la compressione",
                           isOn: $deleteSources)
                }
                .glassSection()

                Button(action: start) {
                    Label(converting ? "Converti" : "Crea archivio", systemImage: converting ? "arrow.triangle.2.circlepath" : "archivebox.fill")
                }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .disabled((!separate && name.trimmingCharacters(in: .whitespaces).isEmpty) || !passwordOK)
            }
            .navigationTitle(converting ? "Converti" : "Comprimi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
        .onAppear {
            format = settings.defaultFormat.singleFileOnly && !singleFile ? .zip : settings.defaultFormat
            store = settings.storeOnly
            encryption = settings.defaultEncryption
            excludeJunk = settings.excludeSystemFiles
            level = settings.defaultLevel
            openPassword = sourcePassword ?? ""
            name = converting ? FileOps.archiveBaseName(sources[0])
                : (sources.count == 1 ? FileOps.splitName(sources[0].lastPathComponent).0 : "Archivio")
        }
        .onChange(of: format) { _, f in if !f.supportsPassword { usePassword = false } }
    }

    private var totalSize: Int64 { sources.reduce(0) { $0 + FileOps.size(of: $1) } }

    private func start() {
        var opts = CreateOptions()
        opts.format = format
        opts.method = store ? .store : .deflate
        opts.password = usePassword ? password : ""
        opts.encryption = encryption
        opts.excludeSystemFiles = excludeJunk
        opts.comment = comment
        opts.level = level
        opts.volumeSize = volumeSize
        opts.encryptFileNames = encryptNames
        let ext = format.fileExtension
        let folder = destinationFolder
        func target(_ base: String) -> URL {
            FileOps.uniqueURL(folder.appendingPathComponent(base.replacingOccurrences(of: "/", with: "-") + "." + ext))
        }
        // un lavoro per archivio da creare
        let jobs: [(sources: [URL], target: URL)] = separate && canSeparate
            ? sources.map { (s: URL) -> (sources: [URL], target: URL) in
                let isFolder = (try? s.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                return ([s], target(isFolder ? s.lastPathComponent : FileOps.splitName(s.lastPathComponent).0))
            }
            : [(sources, target(name.trimmingCharacters(in: .whitespaces)))]
        let srcs = sources
        let del = deleteSources
        let useTrash = settings.useTrash
        let convert = converting
        // la password scritta nel foglio, poi quelle ricordate
        let passwords = (openPassword.isEmpty ? [] : [openPassword])
            + (converting && settings.rememberPasswords ? PasswordVault.candidates(for: sources[0]) : [])
        let remember = settings.rememberPasswords && !opts.password.isEmpty
        let options = opts
        dismiss()
        Task {
            let title = jobs.count > 1 ? "Creazione di \(jobs.count) archivi" : (convert ? "Conversione in " : "Compressione in ") + jobs[0].target.lastPathComponent
            _ = await library.run(title, symbol: convert ? "arrow.triangle.2.circlepath" : "archivebox.fill") { progress in
                var created: [URL] = []
                var used = Set<String>()
                for (i, job) in jobs.enumerated() {
                    let part = progress.portion(Double(i) / Double(jobs.count), Double(i + 1) / Double(jobs.count))
                    // due elementi con lo stesso nome ("foto.jpg" e "foto.png") non devono sovrascriversi
                    let dst = used.contains(job.target.path) ? FileOps.uniqueURL(job.target) : job.target
                    used.insert(dst.path)
                    let files: [URL]
                    if convert {
                        let (reader, password) = try ArchiveService.open(job.sources[0], tryingPasswords: passwords, progress: ArchiveProgress())
                        if reader.needsPassword && password == nil {
                            throw passwords.isEmpty ? ArchiveError.passwordRequired : ArchiveError.wrongPassword
                        }
                        files = try ArchiveConverter.convert(reader, password: password, to: dst, options: options, progress: part)
                    } else {
                        files = try ArchiveCreator.createVolumes(from: job.sources, to: dst, options: options, progress: part)
                    }
                    created += files
                    if remember, let first = files.first { PasswordVault.save(options.password, for: first) }
                }
                if del {
                    for s in srcs {
                        let files = convert ? ((try? Volumes.series(for: s))?.parts ?? [s]) : [s]
                        for f in files { if useTrash { try? FileOps.moveToTrash(f) } else { try? FileManager.default.removeItem(at: f) } }
                    }
                }
                let size = created.reduce(Int64(0)) { $0 + FileOps.size(of: $1) }
                if jobs.count > 1 { return "Creati \(jobs.count) archivi (\(size.byteString))" }
                return created.count > 1 ? "Creato in \(created.count) parti (\(size.byteString))"
                    : "Creato \(created[0].lastPathComponent) (\(size.byteString))"
            }
        }
    }
}

/// Password casuali robuste, senza caratteri che si confondono (0/O, 1/l/I).
enum PasswordGenerator {
    static func make(length: Int = 20) -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        let symbols = Array("-_.!+=")
        var rng = SystemRandomNumberGenerator()
        // un simbolo ogni cinque caratteri: facile da leggere e da scrivere
        return String((0..<length).map { i in (i % 5 == 4 ? symbols : letters).randomElement(using: &rng)! })
    }
}

/// Scelta della dimensione delle parti: valori comuni o personalizzata in MB.
struct VolumeSizePicker: View {
    let title: String
    let allowsNone: Bool
    @Binding var bytes: Int64
    @State private var custom = false
    @State private var megabytes = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(title, selection: Binding(get: { custom ? -1 : bytes }, set: { v in
                custom = v == -1
                bytes = custom ? Int64(max(1, megabytes)) * 1_000_000 : v
            })) {
                if allowsNone { Text("No").tag(Int64(0)) }
                ForEach(Volumes.presets, id: \.bytes) { Text($0.label).tag($0.bytes) }
                Text("Personalizzata…").tag(Int64(-1))
            }
            .tint(Color.izetaAccent)
            if custom {
                GlassTextFieldSurface {
                    HStack {
                        TextField("Dimensione", value: $megabytes, format: .number).keyboardType(.numberPad)
                        Text("MB").foregroundStyle(.secondary)
                    }
                }
                .onChange(of: megabytes) { _, v in bytes = Int64(min(max(1, v), 1_000_000)) * 1_000_000 }
            }
            if bytes > 0 {
                Text("Parti .001, .002…: si riaprono dalla prima con iZeta, 7-Zip, WinRAR e Keka, se stanno nella stessa cartella.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Divide un file qualsiasi in parti più piccole.
struct SplitSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @State private var bytes: Int64 = 25_000_000

    private var size: Int64 { Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }

    var body: some View {
        NavigationStack {
            GlassScreen {
                GlassSectionHeading(title: url.lastPathComponent, subtitle: "Dimensione: \(size.byteString)", symbol: "square.split.2x1.fill")
                    .glassSection()
                VStack(alignment: .leading, spacing: 12) {
                    VolumeSizePicker(title: "Dimensione delle parti", allowsNone: false, bytes: $bytes)
                    Text(bytes < size ? "Verranno create \((size + bytes - 1) / bytes) parti. L'originale resta dov'è."
                                      : "Il file è già più piccolo di una parte.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .glassSection()
                Button {
                    let file = url, part = bytes
                    dismiss()
                    Task {
                        _ = await library.run("Divisione di \(file.lastPathComponent)", symbol: "square.split.2x1.fill") { progress in
                            let parts = try Volumes.split(file, partSize: part, progress: progress)
                            return "Create \(parts.count) parti"
                        }
                    }
                } label: { Label("Dividi", systemImage: "square.split.2x1") }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .disabled(bytes <= 0 || bytes >= size)
            }
            .navigationTitle("Dividi in parti")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
    }
}

/// Opzioni di estrazione (destinazione, password, sovrascrittura).
struct ExtractSheet: View {
    let archive: URL
    let destinationParent: URL
    var selected: [ArchiveEntry]? = nil
    var preopened: ArchiveReader? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @State private var reader: ArchiveReader?
    @State private var loadError: String?
    @State private var needsHeaderPassword = false
    @State private var password = ""
    @State private var reveal = false
    @State private var wrong = false
    @State private var folderName = ""
    @State private var intoFolder = true
    @State private var overwrite: ArchiveService.Overwrite = .keepBoth
    @State private var deleteAfter = false
    @State private var remember = false
    @State private var parent: URL?
    @State private var choosingFolder = false

    var body: some View {
        NavigationStack {
            GlassScreen {
                GlassSectionHeading(title: archive.lastPathComponent, subtitle: summary, symbol: "arrow.up.bin.fill")
                    .glassSection()

                if let loadError {
                    GlassErrorText(message: loadError)
                }

                if needsHeaderPassword || reader?.needsPassword == true {
                    VStack(alignment: .leading, spacing: 10) {
                        GlassFieldLabel("Password")
                        GlassTextFieldSurface {
                            HStack {
                                Group {
                                    if reveal { TextField("Password dell'archivio", text: $password) }
                                    else { SecureField("Password dell'archivio", text: $password) }
                                }
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .onSubmit(unlockHeaders)
                                Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                                Button { if let s = UIPasteboard.general.string { password = s } } label: { Image(systemName: "doc.on.clipboard") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                        }
                        if wrong { Text("Password errata.").font(.footnote).foregroundStyle(.red) }
                        Toggle("Ricorda la password su questo dispositivo", isOn: $remember)
                        if needsHeaderPassword {
                            Button("Sblocca elenco dei file", action: unlockHeaders)
                                .buttonStyle(LiquidGlassButtonStyle())
                        }
                    }
                    .glassSection()
                }

                if reader != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        GlassFieldLabel("Destinazione")
                        Button { choosingFolder = true } label: {
                            HStack {
                                Image(FolderColors.shared.color(for: parent ?? destinationParent).assetName(filled: false))
                                    .resizable().scaledToFit().frame(width: 26, height: 26)
                                Text(destinationLabel).lineLimit(1).truncationMode(.head)
                                Spacer()
                                GlassChevron()
                            }
                        }
                        .buttonStyle(.plain)
                        .glassInset()
                        Toggle("Estrai in una nuova cartella", isOn: $intoFolder.animation())
                        if intoFolder {
                            GlassTextFieldSurface { TextField("Nome cartella", text: $folderName) }
                        }
                        Picker("Se un file esiste già", selection: $overwrite) {
                            ForEach(ArchiveService.Overwrite.allCases) { Text($0.label).tag($0) }
                        }
                        .tint(Color.izetaAccent)
                        if selected == nil {
                            Toggle("Sposta l'archivio nel Cestino dopo l'estrazione", isOn: $deleteAfter)
                        }
                    }
                    .glassSection()

                    Button(action: start) { Label("Estrai", systemImage: "arrow.up.bin.fill") }
                        .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                        .disabled(reader?.needsPassword == true && password.isEmpty)
                } else if loadError == nil && !needsHeaderPassword {
                    ProgressView().frame(maxWidth: .infinity).padding()
                }
            }
            .navigationTitle(selected == nil ? "Estrai" : "Estrai selezione")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
            .sheet(isPresented: $choosingFolder) {
                FolderPicker(items: [], copy: false) { chosen in parent = chosen }
            }
        }
        .onAppear {
            overwrite = settings.overwrite
            intoFolder = settings.extractIntoFolder
            deleteAfter = settings.deleteArchiveAfterExtract
            remember = settings.rememberPasswords
            folderName = FileOps.archiveBaseName(archive)
            let saved = settings.rememberPasswords ? PasswordVault.candidates(for: archive) : []
            password = PasswordVault.load(for: archive) ?? ""
            if let preopened {
                reader = preopened
                if password.isEmpty, preopened.needsPassword { password = saved.first { preopened.checkPassword($0) } ?? "" }
            } else {
                load(trying: saved)
            }
        }
    }

    private var summary: String {
        guard let r = reader else { return needsHeaderPassword ? "Elenco dei file cifrato" : "Lettura…" }
        let files = selected.map { $0.filter { !$0.isDirectory }.count } ?? r.fileCount
        return "\(r.format.displayName) · \(files) file · \(max(0, r.totalSize).byteString)"
    }

    private var destinationLabel: String {
        let p = parent ?? destinationParent
        let rel = Workspace.relativePath(p)
        return rel.isEmpty ? "iZeta" : "iZeta/" + rel
    }

    private func load(trying passwords: [String], typed: Bool = false) {
        let url = archive
        Task.detached {
            do {
                let (r, found) = try ArchiveService.open(url, tryingPasswords: passwords)
                await MainActor.run {
                    reader = r
                    needsHeaderPassword = false
                    loadError = nil
                    if let found { password = found }
                }
            } catch ArchiveError.passwordRequired {
                await MainActor.run { needsHeaderPassword = true; wrong = typed }
            } catch {
                await MainActor.run { loadError = error.localizedDescription }
            }
        }
    }

    private func unlockHeaders() {
        wrong = false
        if needsHeaderPassword { load(trying: [password], typed: true) }
    }

    private func start() {
        guard let reader else { return }
        let pw = password.isEmpty ? nil : password
        if reader.needsPassword, let pw, !reader.checkPassword(pw) {
            wrong = true
            return
        }
        if remember, let pw { PasswordVault.save(pw, for: archive) }
        let base = parent ?? destinationParent
        let dest = intoFolder
            ? FileOps.uniqueURL(base.appendingPathComponent(folderName.isEmpty ? FileOps.archiveBaseName(archive) : folderName, isDirectory: true))
            : base
        let entries = selected ?? (settings.hideMacJunkInArchives ? reader.entries.filter { !ArchiveCreator.isJunkPath($0.path) } : nil)
        let ow = overwrite
        let del = deleteAfter && selected == nil
        let src = archive
        let openAfter = settings.openFolderAfterExtract
        dismiss()
        Task {
            let ok = await library.run("Estrazione di \(src.lastPathComponent)", symbol: "arrow.up.bin.fill") { progress in
                let r = try ArchiveService.extract(reader, entries: entries, to: dest, password: pw, overwrite: ow, progress: progress)
                if del && r.failures.isEmpty { Extraction.trash(src) }
                if !r.failures.isEmpty {
                    let first = r.failures.prefix(3).map { "\($0.0): \($0.1)" }.joined(separator: "\n")
                    throw ArchiveError.io(r.summary + ":\n" + first)
                }
                return r.summary
            }
            if ok && openAfter && intoFolder { library.pendingOpen = dest }
        }
    }
}

/// Scelta di una cartella della libreria (sposta/copia o destinazione).
struct FolderPicker: View {
    let items: [URL]
    let copy: Bool
    var onPick: ((URL) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library

    var body: some View {
        NavigationStack {
            FolderPickerLevel(folder: Workspace.documents, excluded: items, title: "iZeta", action: actionTitle) { dest in
                pick(dest)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
    }

    private var actionTitle: String { onPick != nil ? "Scegli questa cartella" : (copy ? "Copia qui" : "Sposta qui") }

    private func pick(_ dest: URL) {
        if let onPick { onPick(dest); dismiss(); return }
        var n = 0
        for u in items {
            do {
                if copy { _ = try FileOps.copy(u, into: dest) } else {
                    let new = try FileOps.move(u, into: dest)
                    library.relocate(from: u, to: new)
                }
                n += 1
            } catch { library.errorMessage = error.localizedDescription }
        }
        library.refresh()
        library.showToast(copy ? "Copiati \(n) elementi" : "Spostati \(n) elementi")
        dismiss()
    }
}

private struct FolderPickerLevel: View {
    let folder: URL
    let excluded: [URL]
    let title: String
    let action: String
    let pick: (URL) -> Void
    @State private var folders: [URL] = []
    @State private var creating = false
    @State private var newName = "Nuova cartella"

    var body: some View {
        GlassList {
            ForEach(folders, id: \.self) { f in
                NavigationLink {
                    FolderPickerLevel(folder: f, excluded: excluded, title: f.lastPathComponent, action: action, pick: pick)
                } label: {
                    HStack(spacing: 12) {
                        FileThumbnail(url: f, kind: .folder, size: 36)
                        Text(f.lastPathComponent).font(.system(.body, design: .rounded, weight: .semibold))
                        Spacer()
                    }
                    .glassRow()
                }
                .buttonStyle(.plain)
                .glassListRow(top: 4, bottom: 4)
            }
            if folders.isEmpty {
                Text("Nessuna sottocartella").foregroundStyle(.secondary).glassListRow()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button { pick(folder) } label: { Label(action, systemImage: "checkmark") }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .padding(.horizontal, 18).padding(.bottom, 8)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Image(systemName: "folder.badge.plus") }
            }
        }
        .alert("Nuova cartella", isPresented: $creating) {
            TextField("Nome", text: $newName)
            Button("Crea") {
                let u = FileOps.uniqueURL(folder.appendingPathComponent(newName, isDirectory: true))
                try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
                load()
            }
            Button("Annulla", role: .cancel) {}
        }
        .onAppear(perform: load)
    }

    private func load() {
        let ex = Set(excluded.map { FileOps.canonicalPath($0) })
        folders = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .filter { !ex.contains(FileOps.canonicalPath($0)) && $0.lastPathComponent != "Inbox" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

struct RenameSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            GlassScreen {
                GlassTextFieldSurface {
                    TextField("Nome", text: $name)
                        .focused($focused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(save)
                }
                Button("Rinomina", action: save)
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .navigationTitle("Rinomina")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
        .presentationDetents([.height(240)])
        .onAppear { name = url.lastPathComponent; focused = true }
    }

    private func save() {
        do {
            let new = try FileOps.rename(url, to: name)
            library.relocate(from: url, to: new)
            library.refresh()
            dismiss()
        } catch {
            library.errorMessage = error.localizedDescription
        }
    }
}

/// Dettagli del file con impronte MD5/SHA-1/SHA-256.
struct FileInfoSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var item: FileItem?
    @State private var folderSize: Int64?
    @State private var hashes: [(String, String)] = []
    @State private var hashing = false
    @State private var expected = ""

    private var expectedClean: String { expected.lowercased().filter(\.isHexDigit) }

    var body: some View {
        NavigationStack {
            GlassScreen {
                if let item {
                    HStack(spacing: 14) {
                        FileThumbnail(url: url, kind: item.kind, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).font(.system(.headline, design: .rounded, weight: .bold)).lineLimit(3)
                            Text(kindLabel).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .glassSection()

                    VStack(alignment: .leading, spacing: 14) {
                        GlassDetailRow(title: "Dimensione",
                                       value: (item.isDirectory ? (folderSize ?? 0) : item.size).byteString
                                            + (item.isDirectory ? "" : " (\(item.size.formatted()) byte)"),
                                       symbol: "scalemass")
                        GlassDivider()
                        GlassDetailRow(title: "Posizione", value: "iZeta/" + Workspace.relativePath(url.deletingLastPathComponent()),
                                       symbol: "folder")
                        GlassDivider()
                        GlassDetailRow(title: "Creato", value: item.created.formatted(date: .long, time: .standard), symbol: "calendar.badge.plus")
                        GlassDivider()
                        GlassDetailRow(title: "Modificato", value: item.modified.formatted(date: .long, time: .standard), symbol: "calendar")
                        if let f = ArchiveFormat.detect(url) {
                            GlassDivider()
                            GlassDetailRow(title: "Formato riconosciuto", value: f.displayName, symbol: f.symbol)
                        }
                    }
                    .glassSection()

                    if !item.isDirectory {
                        VStack(alignment: .leading, spacing: 14) {
                            GlassSectionHeading(title: "Impronte digitali", subtitle: "Per verificare che il file sia integro.",
                                                symbol: "number")
                            if hashes.isEmpty {
                                Button { computeHashes() } label: {
                                    if hashing { ProgressView() } else { Label("Calcola CRC-32, MD5 e SHA", systemImage: "function") }
                                }
                                .buttonStyle(LiquidGlassButtonStyle())
                                .disabled(hashing)
                            }
                            if !hashes.isEmpty {
                                GlassTextFieldSurface {
                                    TextField("Incolla qui l'impronta da confrontare", text: $expected)
                                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                                        .font(.system(.footnote, design: .monospaced))
                                }
                                if !expectedClean.isEmpty {
                                    let match = hashes.first { $0.1 == expectedClean }
                                    Label(match.map { "Corrisponde (\($0.0)): il file è integro." } ?? "Nessuna corrispondenza: il file è diverso dall'originale.",
                                          systemImage: match == nil ? "xmark.octagon.fill" : "checkmark.seal.fill")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(match == nil ? Color.red : Color.green)
                                }
                            }
                            ForEach(hashes, id: \.0) { h in
                                VStack(alignment: .leading, spacing: 4) {
                                    GlassFieldLabel(h.0)
                                    Text(h.1).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                                }
                                .contextMenu { Button("Copia") { UIPasteboard.general.string = h.1 } }
                            }
                        }
                        .glassSection()
                    }
                }
            }
            .navigationTitle("Informazioni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } } }
        }
        .onAppear {
            item = FileItem.load(url)
            if item?.isDirectory == true {
                let u = url
                Task.detached { let s = FileOps.size(of: u); await MainActor.run { folderSize = s } }
            }
        }
    }

    private var kindLabel: String {
        guard let item else { return "" }
        if item.isDirectory { return "Cartella · \(item.childCount ?? 0) elementi" }
        return url.pathExtension.isEmpty ? "File" : "File .\(url.pathExtension.uppercased())"
    }

    private func computeHashes() {
        hashing = true
        let u = url
        Task.detached {
            var crc = CRC32(), md5 = Insecure.MD5(), sha1 = Insecure.SHA1(), sha256 = SHA256(), sha512 = SHA512()
            if let h = try? FileHandle(forReadingFrom: u) {
                while let d = try? h.read(upToCount: 1 << 20), !d.isEmpty {
                    crc.update(d); md5.update(data: d); sha1.update(data: d); sha256.update(data: d); sha512.update(data: d)
                }
                try? h.close()
            }
            func hex<D: Digest>(_ d: D) -> String { d.map { String(format: "%02x", $0) }.joined() }
            let out = [("CRC-32", String(format: "%08x", crc.value)), ("MD5", hex(md5.finalize())), ("SHA-1", hex(sha1.finalize())),
                       ("SHA-256", hex(sha256.finalize())), ("SHA-512", hex(sha512.finalize()))]
            await MainActor.run { hashes = out; hashing = false }
        }
    }
}
