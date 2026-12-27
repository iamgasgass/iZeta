import SwiftUI

/// Creazione di un pacchetto .deb: da una cartella con DEBIAN/control oppure da qualsiasi elemento, compilando i dati.
struct MakeDebSheet: View {
    let sources: [URL]
    let destinationFolder: URL
    @State private var control = DebControl()
    @State private var controlFiles: [URL] = []
    @State private var options = DebOptions()
    @State private var hasControl = false
    /// Vero: il contenuto della cartella va nella radice "/" del dispositivo.
    @State private var contentIsRoot = false
    @State private var installPath = "/"
    @State private var scripts: [String: String] = [:]
    @State private var failure: String?
    @State private var showProblems = false
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library

    private static let architectures = ["iphoneos-arm", "iphoneos-arm64", "iphoneos-arm64e", "all"]
    private static let sections = ["Tweaks", "Applications", "Themes", "Fonts", "Utilities", "System", "Development", "Widgets"]
    private static let scriptNames = [("preinst", "Prima dell'installazione"), ("postinst", "Dopo l'installazione"),
                                      ("prerm", "Prima della rimozione"), ("postrm", "Dopo la rimozione")]

    private var singleFolder: URL? { sources.count == 1 && Transfer.isFolder(sources[0]) ? sources[0] : nil }

    var body: some View {
        NavigationStack {
            GlassScreen {
                VStack(alignment: .leading, spacing: 12) {
                    GlassSectionHeading(title: hasControl ? "Cartella pronta" : "Dati del pacchetto",
                                        subtitle: hasControl
                                            ? "I dati vengono da DEBIAN/control. Le modifiche fatte qui valgono solo per questo pacchetto."
                                            : "Compila i dati che di solito stanno in DEBIAN/control.",
                                        symbol: "shippingbox.fill")
                    field("Identificativo (Package)", "Package", "com.esempio.pacchetto")
                    field("Nome", "Name", "Il mio pacchetto")
                    field("Versione", "Version", "1.0.0")
                    GlassFieldLabel("Architettura")
                    HStack {
                        GlassTextFieldSurface { plain(TextField("iphoneos-arm64", text: value("Architecture"))) }
                        Menu {
                            ForEach(Self.architectures, id: \.self) { a in Button(a) { control["Architecture"] = a } }
                        } label: { Image(systemName: "chevron.up.chevron.down").padding(10) }
                    }
                    field("Descrizione", "Description", "Che cosa contiene", lines: 1...5)
                }
                .glassSection()

                VStack(alignment: .leading, spacing: 12) {
                    GlassSectionHeading(title: "Altri dati", symbol: "text.badge.plus")
                    field("Responsabile (Maintainer)", "Maintainer", "Nome <indirizzo@esempio.it>")
                    field("Autore", "Author", "Nome")
                    GlassFieldLabel("Sezione")
                    HStack {
                        GlassTextFieldSurface { plain(TextField("Tweaks", text: value("Section"))) }
                        Menu {
                            ForEach(Self.sections, id: \.self) { a in Button(a) { control["Section"] = a } }
                        } label: { Image(systemName: "chevron.up.chevron.down").padding(10) }
                    }
                    field("Dipendenze", "Depends", "firmware (>= 15.0), altro-pacchetto")
                    field("Conflitti", "Conflicts", "pacchetto-vecchio")
                    field("Sostituisce", "Replaces", "pacchetto-vecchio")
                    field("Pagina web", "Homepage", "https://")
                }
                .glassSection()

                if !hasControl {
                    VStack(alignment: .leading, spacing: 12) {
                        GlassSectionHeading(title: "Dove si installa", symbol: "folder.fill")
                        if singleFolder != nil {
                            Toggle("La cartella rappresenta la radice «/»", isOn: $contentIsRoot)
                            Text(contentIsRoot
                                 ? "Si installa solo il contenuto: «\(sources[0].lastPathComponent)/usr/bin/prova» diventa «/usr/bin/prova»."
                                 : "Si installa la cartella intera nel percorso indicato.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if !contentIsRoot {
                            GlassTextFieldSurface { plain(TextField("/", text: $installPath)) }
                            Text(preview).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    .glassSection()
                }

                VStack(alignment: .leading, spacing: 12) {
                    GlassSectionHeading(title: "Script", subtitle: "Facoltativi. Li esegue il gestore di pacchetti, non iZeta.", symbol: "terminal")
                    ForEach(Self.scriptNames, id: \.0) { name, label in
                        if controlFiles.contains(where: { $0.lastPathComponent == name }) {
                            Label("\(name) (dalla cartella DEBIAN)", systemImage: "checkmark.circle.fill").font(.subheadline)
                        } else {
                            DisclosureGroup("\(label) · \(name)") {
                                GlassTextFieldSurface {
                                    TextField("#!/bin/sh", text: Binding(get: { scripts[name] ?? "" }, set: { scripts[name] = $0 }), axis: .vertical)
                                        .lineLimit(3...12)
                                        .font(.system(.footnote, design: .monospaced))
                                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                                }
                                .padding(.top, 8)
                            }
                            .font(.subheadline)
                        }
                    }
                    let others = controlFiles.map(\.lastPathComponent).filter { n in !Self.scriptNames.contains { $0.0 == n } && n != "md5sums" }
                    if !others.isEmpty { Text("Inclusi anche: \(others.joined(separator: ", "))").font(.footnote).foregroundStyle(.secondary) }
                }
                .tint(Color.izetaAccent)
                .glassSection()

                VStack(alignment: .leading, spacing: 12) {
                    GlassSectionHeading(title: "Opzioni", symbol: "slider.horizontal.3")
                    Picker("Compressione", selection: $options.compression) { ForEach(DebOptions.Compression.allCases) { Text($0.label).tag($0) } }
                    Picker("Livello", selection: $options.level) { ForEach(CompressionLevel.allCases) { Text($0.label).tag($0) } }
                    Toggle("Rendi eseguibili programmi e script", isOn: $options.fixPermissions)
                    Toggle("Escludi file di sistema (.DS_Store…)", isOn: $options.excludeSystemFiles)
                    Toggle("Aggiungi le impronte MD5 dei file", isOn: $options.writeChecksums)
                }
                .tint(Color.izetaAccent)
                .glassSection()

                if showProblems && !control.problems.isEmpty { GlassErrorText(message: control.problems.joined(separator: "\n")) }
                if let failure { GlassErrorText(message: failure) }

                Button { create() } label: { Label("Crea \(control.problems.isEmpty ? control.fileName : "pacchetto")", systemImage: "shippingbox.fill") }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                if let f = singleFolder, !hasControl {
                    Button { saveControl(in: f) } label: { Label("Salva i dati in DEBIAN/control", systemImage: "square.and.arrow.down") }
                        .buttonStyle(LiquidGlassButtonStyle())
                }
            }
            .navigationTitle("Crea pacchetto DEB")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
        .onAppear(perform: load)
    }

    private var preview: String {
        let base = "/" + ArchiveEntry.normalize(installPath)
        return sources.prefix(3).map { (base == "/" ? "" : base) + "/" + $0.lastPathComponent }.joined(separator: "\n")
    }

    private func value(_ name: String) -> Binding<String> { Binding(get: { control[name] }, set: { control[name] = $0 }) }

    private func plain(_ f: some View) -> some View { f.textInputAutocapitalization(.never).autocorrectionDisabled() }

    private func field(_ title: String, _ name: String, _ prompt: String, lines: ClosedRange<Int>? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            GlassFieldLabel(title)
            GlassTextFieldSurface {
                if let lines { TextField(prompt, text: value(name), axis: .vertical).lineLimit(lines) }
                else { plain(TextField(prompt, text: value(name))) }
            }
        }
    }

    private func load() {
        guard control.fields.isEmpty else { return }
        if let f = singleFolder, DebPackage.isPackageFolder(f) {
            do {
                let s = try DebPackage.source(folder: f)
                control = s.control
                controlFiles = s.controlFiles
                hasControl = true
                return
            } catch { failure = error.localizedDescription }
        }
        let base = FileOps.splitName(sources.first?.lastPathComponent ?? "pacchetto").0
        let id = base.lowercased().folding(options: .diacriticInsensitive, locale: nil).map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let clean = String(id).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        control["Package"] = "com.example." + (clean.isEmpty ? "pacchetto" : clean)
        control["Name"] = base
        control["Version"] = "1.0.0"
        control["Architecture"] = "iphoneos-arm64"
        control["Section"] = "Tweaks"
        // una cartella che contiene già "Library", "usr"… è pensata come radice
        if let f = singleFolder {
            let names = Set((try? FileManager.default.contentsOfDirectory(atPath: f.path)) ?? [])
            contentIsRoot = !names.isDisjoint(with: ["Library", "usr", "Applications", "System", "var", "etc", "bin", "sbin", "private", "opt"])
        }
    }

    private func create() {
        showProblems = true
        guard control.problems.isEmpty else { return }
        var s = DebSource()
        s.control = control
        s.controlFiles = controlFiles
        do {
            if let f = singleFolder, hasControl || contentIsRoot {
                s.payload = try FileManager.default.contentsOfDirectory(at: f, includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent != DebPackage.controlFolder }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
            } else {
                s.payload = sources
                s.installPath = installPath
            }
        } catch { failure = error.localizedDescription; return }
        let texts = scripts.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let source = s, o = options
        let dst = FileOps.uniqueURL(destinationFolder.appendingPathComponent(control.fileName))
        dismiss()
        Task {
            _ = await library.run("Creazione di \(dst.lastPathComponent)", symbol: "shippingbox.fill") { progress in
                var source = source
                let folder = Workspace.temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                for (name, text) in texts {
                    let u = folder.appendingPathComponent(name)
                    try Data(Self.script(text).utf8).write(to: u)
                    source.controlFiles.append(u)
                }
                try DebPackage.build(source, to: dst, options: o, progress: progress)
                return "Creato \(dst.lastPathComponent)"
            }
        }
    }

    /// Uno script senza "#!" non partirebbe; i ritorni a capo di Windows lo romperebbero.
    nonisolated private static func script(_ text: String) -> String {
        let t = text.replacingOccurrences(of: "\r\n", with: "\n")
        return (t.hasPrefix("#!") ? "" : "#!/bin/sh\n") + t + (t.hasSuffix("\n") ? "" : "\n")
    }

    private func saveControl(in folder: URL) {
        showProblems = true
        guard control.problems.isEmpty else { return }
        do {
            let meta = folder.appendingPathComponent(DebPackage.controlFolder, isDirectory: true)
            try FileManager.default.createDirectory(at: meta, withIntermediateDirectories: true)
            try Data(control.text.utf8).write(to: meta.appendingPathComponent("control"), options: .atomic)
            for (name, text) in scripts where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let u = meta.appendingPathComponent(name)
                try Data(Self.script(text).utf8).write(to: u, options: .atomic)
                _ = try FileMode.apply(FileMode(mode: 0o755), to: u, recursive: false)
            }
            library.refresh()
            library.showToast("Salvato DEBIAN/control")
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

/// Dati, script e contenuto di un pacchetto .deb.
struct DebInfoSheet: View {
    let url: URL
    @State private var info: DebPackage.Info?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library

    var body: some View {
        NavigationStack {
            GlassScreen {
                if let info {
                    VStack(alignment: .leading, spacing: 14) {
                        GlassSectionHeading(title: info.control["Name"].isEmpty ? info.control["Package"] : info.control["Name"],
                                            subtitle: "\(info.files.filter { !$0.isDirectory }.count) file · \(info.dataMember)", symbol: "shippingbox.fill")
                        ForEach(Array(info.control.fields.enumerated()), id: \.offset) { _, f in
                            VStack(alignment: .leading, spacing: 3) {
                                GlassFieldLabel(f.name)
                                Text(f.value).font(.subheadline).textSelection(.enabled)
                            }
                        }
                    }
                    .glassSection()

                    Button { dismiss(); unpackDeb(url, library: library) } label: {
                        Label("Scomponi in una cartella", systemImage: "shippingbox.and.arrow.backward")
                    }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))

                    if !info.controlFiles.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            GlassSectionHeading(title: "Script e file di controllo", symbol: "terminal")
                            ForEach(info.controlFiles, id: \.name) { f in
                                DisclosureGroup(f.name) {
                                    Text(f.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading).glassInset()
                                }
                            }
                        }
                        .tint(Color.izetaAccent)
                        .glassSection()
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        GlassSectionHeading(title: "File installati", symbol: "doc.on.doc")
                        ForEach(Array(info.files.filter { !$0.isDirectory }.prefix(300).enumerated()), id: \.offset) { _, f in
                            Text("/" + f.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                        if info.files.count > 300 { Text("Apri il pacchetto come archivio per vedere tutto.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    .glassSection()
                } else if let failure {
                    GlassErrorText(message: failure)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } } }
        }
        .task {
            let u = url
            do { info = try await Task.detached { try DebPackage.read(u) }.value } catch { failure = error.localizedDescription }
        }
    }
}
