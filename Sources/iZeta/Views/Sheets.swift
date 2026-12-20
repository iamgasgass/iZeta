import SwiftUI
import CryptoKit

/// Crea un archivio dagli elementi scelti.
struct CompressSheet: View {
    let sources: [URL]
    let destinationFolder: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @State private var name = ""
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
    @State private var sevenZipLevel: UInt8 = 5
    @State private var encryptNames = true

    private var singleFile: Bool {
        sources.count == 1 && (try? sources[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true
    }
    private var formats: [CreateFormat] { CreateFormat.allCases.filter { !$0.singleFileOnly || singleFile } }
    private var passwordOK: Bool { !usePassword || (!password.isEmpty && password == confirm) }

    var body: some View {
        NavigationStack {
            GlassScreen {
                GlassSectionHeading(title: sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) elementi",
                                    subtitle: "Dimensione totale: \(totalSize.byteString)", symbol: "archivebox.fill")
                    .glassSection()

                VStack(alignment: .leading, spacing: 12) {
                    GlassFieldLabel("Nome dell'archivio")
                    GlassTextFieldSurface {
                        HStack {
                            TextField("Nome", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Text("." + format.fileExtension).foregroundStyle(.secondary)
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
                        if format == .sevenZip {
                            Picker("Compressione", selection: $sevenZipLevel) {
                                Text("Veloce").tag(UInt8(1))
                                Text("Normale").tag(UInt8(5))
                                Text("Massima").tag(UInt8(9))
                            }
                            .pickerStyle(.segmented)
                        } else {
                            Picker("Compressione", selection: $store) {
                                Text("Normale (Deflate)").tag(false)
                                Text("Nessuna (più veloce)").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        Toggle("Proteggi con password", isOn: $usePassword.animation())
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
                    Toggle("Escludi file di sistema (.DS_Store, __MACOSX…)", isOn: $excludeJunk)
                    Toggle("Elimina gli originali dopo la compressione", isOn: $deleteSources)
                }
                .glassSection()

                Button(action: start) {
                    Label("Crea archivio", systemImage: "archivebox.fill")
                }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !passwordOK)
            }
            .navigationTitle("Comprimi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
        .onAppear {
            format = settings.defaultFormat.singleFileOnly && !singleFile ? .zip : settings.defaultFormat
            store = settings.storeOnly
            encryption = settings.defaultEncryption
            excludeJunk = settings.excludeSystemFiles
            name = sources.count == 1 ? FileOps.splitName(sources[0].lastPathComponent).0 : "Archivio"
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
        opts.sevenZipLevel = sevenZipLevel
        opts.encryptFileNames = encryptNames
        let dst = FileOps.uniqueURL(destinationFolder.appendingPathComponent(
            name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-") + "." + format.fileExtension))
        let srcs = sources
        let del = deleteSources
        let useTrash = settings.useTrash
        dismiss()
        Task {
            _ = await library.run("Compressione in \(dst.lastPathComponent)", symbol: "archivebox.fill") { progress in
                try ArchiveCreator.create(from: srcs, to: dst, options: opts, progress: progress)
                if del {
                    for s in srcs { if useTrash { try? FileOps.moveToTrash(s) } else { try? FileManager.default.removeItem(at: s) } }
                }
                let size = (try? dst.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                return "Creato \(dst.lastPathComponent) (\(Int64(size).byteString))"
            }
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
            password = PasswordVault.load(for: archive) ?? ""
            if let preopened { reader = preopened } else { load(password: password.isEmpty ? nil : password) }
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

    private func load(password: String?) {
        let url = archive
        Task.detached {
            do {
                let r = try ArchiveService.open(url, password: password)
                await MainActor.run { reader = r; needsHeaderPassword = false; loadError = nil }
            } catch ArchiveError.passwordRequired {
                await MainActor.run { needsHeaderPassword = true }
            } catch ArchiveError.wrongPassword {
                await MainActor.run { needsHeaderPassword = true; wrong = true }
            } catch {
                await MainActor.run { loadError = error.localizedDescription }
            }
        }
    }

    private func unlockHeaders() {
        wrong = false
        if needsHeaderPassword { load(password: password) }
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
                if del && r.failures.isEmpty { try? FileOps.moveToTrash(src) }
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
                                    if hashing { ProgressView() } else { Label("Calcola MD5, SHA-1, SHA-256", systemImage: "function") }
                                }
                                .buttonStyle(LiquidGlassButtonStyle())
                                .disabled(hashing)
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
            var md5 = Insecure.MD5(), sha1 = Insecure.SHA1(), sha256 = SHA256()
            if let h = try? FileHandle(forReadingFrom: u) {
                while let d = try? h.read(upToCount: 1 << 20), !d.isEmpty {
                    md5.update(data: d); sha1.update(data: d); sha256.update(data: d)
                }
                try? h.close()
            }
            func hex<D: Digest>(_ d: D) -> String { d.map { String(format: "%02x", $0) }.joined() }
            let out = [("MD5", hex(md5.finalize())), ("SHA-1", hex(sha1.finalize())), ("SHA-256", hex(sha256.finalize()))]
            await MainActor.run { hashes = out; hashing = false }
        }
    }
}
