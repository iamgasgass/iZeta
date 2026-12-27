import SwiftUI
import PhotosUI

struct ToolsView: View {
    #if DEBUG
    @State private var sampleServer = ProcessInfo.processInfo.arguments.contains("-ShowServer")
    @State private var sampleUsage = ProcessInfo.processInfo.arguments.contains("-ShowUsage")
    #endif

    var body: some View {
        GlassScreen {
            GlassSectionHeading(title: "Strumenti", subtitle: "Trasferimenti, conversioni e manutenzione.", symbol: "wand.and.stars")
                .glassSection()
            NavigationLink { ServersView() } label: {
                toolRow("Server", "Sfoglia computer, NAS e server SMB, SFTP, FTP e WebDAV.", "externaldrive.badge.wifi")
            }
            .buttonStyle(.plain)
            NavigationLink { DownloadsView() } label: {
                toolRow("Scaricamenti", "Scarica un file da un indirizzo web.", "arrow.down.circle")
            }
            .buttonStyle(.plain)
            NavigationLink { DiskUsageView(folder: Workspace.documents) } label: {
                toolRow("Spazio occupato", "Scopri quali file e cartelle occupano di più.", "chart.pie")
            }
            .buttonStyle(.plain)
            NavigationLink { WiFiTransferView() } label: {
                toolRow("Trasferimento Wi-Fi", "Dal browser del computer o come disco di rete WebDAV.", "wifi")
            }
            .buttonStyle(.plain)
            NavigationLink { ImagesToPDFView() } label: {
                toolRow("Foto in PDF", "Unisci immagini in un unico documento PDF.", "doc.richtext")
            }
            .buttonStyle(.plain)
            NavigationLink { PhotoCompressView() } label: {
                toolRow("Comprimi foto e video", "Crea un archivio ZIP direttamente dalla libreria Foto.", "photo.stack")
            }
            .buttonStyle(.plain)
            NavigationLink { TrashView() } label: {
                toolRow("Cestino", "Recupera gli elementi eliminati negli ultimi 30 giorni.", "trash")
            }
            .buttonStyle(.plain)
            NavigationLink { FormatsView() } label: {
                toolRow("Formati supportati", "Tutti i tipi di archivio e documento gestiti.", "list.bullet.rectangle")
            }
            .buttonStyle(.plain)
        }
        .navigationTitle("Strumenti")
        #if DEBUG
        .sheet(isPresented: $sampleServer) { ServerEditSheet(server: RemoteServer(kind: .smb)) }
        .navigationDestination(isPresented: $sampleUsage) { DiskUsageView(folder: Workspace.documents) }
        #endif
    }

    private func toolRow(_ title: String, _ subtitle: String, _ symbol: String) -> some View {
        HStack(spacing: 13) {
            GlassIconBadge(symbol: symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(.body, design: .rounded, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            Spacer()
            GlassChevron()
        }
        .glassRow()
    }
}

struct WiFiTransferView: View {
    @State private var server = WebServer.shared
    @Environment(LibraryStore.self) private var library

    var body: some View {
        GlassScreen {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeading(title: server.isRunning ? "Server attivo" : "Server spento",
                                    subtitle: "Computer e iPhone devono essere sulla stessa rete Wi-Fi. Tieni l'app aperta durante il trasferimento.",
                                    symbol: server.isRunning ? "wifi" : "wifi.slash")
                if server.isRunning {
                    if let addr = server.address {
                        VStack(alignment: .leading, spacing: 6) {
                            GlassFieldLabel("Apri nel browser del computer")
                            Text(addr)
                                .font(.system(.title3, design: .monospaced, weight: .bold))
                                .textSelection(.enabled)
                        }
                        .glassInset()
                        .contextMenu { Button("Copia") { UIPasteboard.general.string = addr } }
                        Text("Lo stesso indirizzo funziona come disco WebDAV: nel Finder «Vai › Connessione al server», in Windows «Connetti unità di rete».")
                            .font(.footnote).foregroundStyle(.secondary)
                        if !server.password.isEmpty {
                            GlassDetailRow(title: "Accesso", value: "Utente «\(server.user)» e la tua password", symbol: "person.badge.key")
                        }
                        if server.readOnly { GlassStatusPill(title: "Sola lettura", symbol: "lock") }
                    } else {
                        GlassErrorText(message: "Nessuna rete Wi-Fi rilevata.")
                    }
                    if !server.log.isEmpty {
                        GlassFieldLabel("Attività")
                        ForEach(server.log.suffix(8).reversed(), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if let e = server.error { GlassErrorText(message: e) }
                if !server.isRunning {
                    GlassFieldLabel("Utente")
                    GlassTextFieldSurface { TextField("izeta", text: $server.user).textInputAutocapitalization(.never).autocorrectionDisabled() }
                    GlassFieldLabel("Password (vuota = accesso libero)")
                    GlassTextFieldSurface { SecureField("Nessuna", text: $server.password).textContentType(.oneTimeCode) }
                    if server.password.isEmpty {
                        Label("Senza password chiunque sulla stessa rete può vedere i tuoi file.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                    }
                    Toggle("Sola lettura", isOn: $server.readOnly)
                    HStack {
                        Text("Porta")
                        Spacer()
                        TextField("8080", value: $server.port, format: .number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 90)
                    }
                }
                Button {
                    if server.isRunning { server.stop() } else { server.start() }
                } label: {
                    Label(server.isRunning ? "Ferma" : "Avvia", systemImage: server.isRunning ? "stop.fill" : "play.fill")
                }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
            }
            .glassSection()
        }
        .navigationTitle("Trasferimento Wi-Fi")
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: server.changes) { _, _ in library.refresh() }
    }
}

struct ImagesToPDFView: View {
    @State private var items: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var name = "Documento"
    @Environment(LibraryStore.self) private var library

    var body: some View {
        GlassScreen {
            PhotosPicker(selection: $items, matching: .images) {
                Label(images.isEmpty ? "Scegli le foto" : "\(images.count) foto selezionate", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LiquidGlassButtonStyle())
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                            Image(uiImage: img).resizable().scaledToFill().frame(width: 74, height: 100)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                GlassTextFieldSurface { TextField("Nome del PDF", text: $name) }
                Button {
                    let dst = FileOps.uniqueURL(Workspace.documents.appendingPathComponent(name + ".pdf"))
                    PDFMaker.write(images: images, to: dst)
                    library.refresh()
                    library.showToast("Creato \(dst.lastPathComponent)")
                    images = []; items = []
                } label: { Label("Crea PDF", systemImage: "doc.badge.plus") }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
            }
        }
        .navigationTitle("Foto in PDF")
        .onChange(of: items) { _, list in
            Task {
                var out: [UIImage] = []
                for i in list {
                    if let d = try? await i.loadTransferable(type: Data.self), let img = UIImage(data: d) { out.append(img) }
                }
                images = out
            }
        }
    }
}

/// Seleziona elementi da Foto e li comprime subito in ZIP (formati originali, metadati inclusi).
struct PhotoCompressView: View {
    @State private var items: [PhotosPickerItem] = []
    @State private var name = "Foto"
    @Environment(LibraryStore.self) private var library

    var body: some View {
        GlassScreen {
            GlassSectionHeading(title: "Da Foto a ZIP", subtitle: "Ideale per inviare molti scatti in un solo file, senza perdita di qualità.",
                                symbol: "photo.stack")
                .glassSection()
            PhotosPicker(selection: $items, matching: .any(of: [.images, .videos, .livePhotos]), preferredItemEncoding: .current) {
                Label(items.isEmpty ? "Scegli foto e video" : "\(items.count) elementi", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LiquidGlassButtonStyle())
            GlassTextFieldSurface { TextField("Nome dell'archivio", text: $name) }
            Button(action: run) { Label("Crea ZIP", systemImage: "archivebox.fill") }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .disabled(items.isEmpty)
        }
        .navigationTitle("Comprimi foto")
    }

    private func run() {
        let list = items
        let archiveName = name.isEmpty ? "Foto" : name
        items = []
        Task {
            let staging = Workspace.temp.appendingPathComponent("foto-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            var files: [URL] = []
            for i in list {
                if let p = try? await i.loadTransferable(type: PickedFile.self) {
                    let dst = FileOps.uniqueURL(staging.appendingPathComponent(p.url.lastPathComponent))
                    try? FileManager.default.moveItem(at: p.url, to: dst)
                    files.append(dst)
                }
            }
            let dst = FileOps.uniqueURL(Workspace.documents.appendingPathComponent(archiveName + ".zip"))
            let sources = files
            _ = await library.run("Creazione di \(dst.lastPathComponent)", symbol: "archivebox.fill") { progress in
                var o = CreateOptions()
                o.method = .store // foto e video sono già compressi
                try ArchiveCreator.create(from: sources, to: dst, options: o, progress: progress)
                try? FileManager.default.removeItem(at: staging)
                return "Creato \(dst.lastPathComponent)"
            }
        }
    }
}

struct TrashView: View {
    @Environment(LibraryStore.self) private var library
    @State private var entries: [(holder: URL, item: URL, origin: String)] = []
    @State private var confirmEmpty = false

    var body: some View {
        GlassList {
            if entries.isEmpty {
                GlassEmptyState(symbol: "trash", title: "Il Cestino è vuoto",
                                message: "Gli elementi eliminati restano qui per 30 giorni.").glassListRow()
            }
            ForEach(entries, id: \.holder) { e in
                FileRow(item: FileItem.load(e.item))
                    .glassListRow(top: 4, bottom: 4)
                    .swipeActions {
                        Button(role: .destructive) {
                            try? FileManager.default.removeItem(at: e.holder); load()
                        } label: { Label("Elimina", systemImage: "trash") }
                        Button { restore(e) } label: { Label("Ripristina", systemImage: "arrow.uturn.backward") }.tint(.green)
                    }
                    .contextMenu {
                        Button { restore(e) } label: { Label("Ripristina", systemImage: "arrow.uturn.backward") }
                        Button(role: .destructive) { try? FileManager.default.removeItem(at: e.holder); load() } label: {
                            Label("Elimina definitivamente", systemImage: "trash")
                        }
                    }
            }
        }
        .navigationTitle("Cestino")
        .toolbar {
            if !entries.isEmpty {
                Button("Svuota", role: .destructive) { confirmEmpty = true }
            }
        }
        .confirmationDialog("Svuotare il Cestino?", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Svuota", role: .destructive) {
                try? FileManager.default.removeItem(at: Workspace.trash)
                load()
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        let holders = (try? FileManager.default.contentsOfDirectory(at: Workspace.trash, includingPropertiesForKeys: nil)) ?? []
        entries = holders.compactMap { h in
            let content = (try? FileManager.default.contentsOfDirectory(at: h, includingPropertiesForKeys: nil))?
                .first { $0.lastPathComponent != ".origin" }
            guard let content else { try? FileManager.default.removeItem(at: h); return nil }
            let origin = (try? String(contentsOf: h.appendingPathComponent(".origin"), encoding: .utf8)) ?? ""
            return (h, content, origin)
        }
    }

    private func restore(_ e: (holder: URL, item: URL, origin: String)) {
        var dir = Workspace.url(forRelative: e.origin)
        if !FileManager.default.fileExists(atPath: dir.path) { dir = Workspace.documents }
        if (try? FileOps.move(e.item, into: dir)) != nil {
            try? FileManager.default.removeItem(at: e.holder)
            library.refresh()
            library.showToast("Ripristinato")
        }
        load()
    }
}

struct FormatsView: View {
    private let groups: [(String, String, [String])] = [
        ("Archivi: apertura ed estrazione", "archivebox.fill",
         ["ZIP, ZIPX (Deflate, Deflate64, BZip2, LZMA, Zstandard, XZ, PPMd) con Zip64", "ZIP cifrati AES-128/192/256 e ZipCrypto",
          "RAR 1.5–5 anche multivolume e con password", "7Z (LZMA, LZMA2, PPMd, BZip2, Deflate, filtri BCJ/ARM64)",
          "7Z cifrati AES-256, anche con elenco dei file nascosto",
          "TAR anche compresso: GZ, BZ2, XZ, ZST, LZ4, LZMA, LZIP, Z, Brotli", "GZ, BZ2, XZ, ZST, LZMA, LZIP, LZ4, Z, Zlib, Brotli, LZFSE",
          "Archivi divisi: .001, .z01…zip, RAR multivolume", "CAB (MSZIP, LZX), LHA/LZH, RPM, WARC",
          "PKG, XIP e XAR di macOS, Payload PBZX", "Programmi autoestraenti (.exe, .run) con ZIP, 7Z, RAR o CAB",
          "ISO 9660 (Joliet e Rock Ridge)", "CPIO, AR, DEB, IPK, librerie .a", "Apple Archive (.aar/.yaa)",
          "IPA, APK, JAR, EPUB, CBZ/CBR/CB7, XPI, Office e iWork esplorabili"]),
        ("Archivi: creazione", "plus.rectangle.on.folder.fill",
         ["ZIP con password AES-256 o ZipCrypto", "7Z (LZMA2) con password AES-256 e nomi dei file cifrati", "TAR, TAR.GZ, TAR.BZ2, TAR.XZ, TAR.ZST, TAR.LZ4", "Apple Archive (LZFSE)",
          "GZ, BZ2, XZ, ZST, LZ4, LZFSE per singoli file", "Tre livelli di compressione e divisione in parti",
          "Pacchetti DEB da una cartella", "Modifica degli ZIP: aggiungi, rinomina, elimina senza ricomprimere", "Conversione tra formati"]),
        ("Documenti e media", "doc.richtext.fill",
         ["PDF (con annotazioni), Word, Excel, PowerPoint, Pages, Numbers, Keynote, RTF",
          "Immagini: JPG, PNG, HEIC, GIF, WebP, TIFF, RAW, SVG", "Video: MP4, MOV, M4V, 3GP; audio: MP3, AAC, M4A, WAV, AIFF, FLAC",
          "Modelli 3D e AR: USDZ, Reality, OBJ, STL", "Testo e codice con modifica: TXT, MD, JSON, XML, YAML, CSV, plist, sorgenti",
          "Database SQLite, property list e JSON ad albero", "Eseguibili Mach-O e cataloghi Assets.car", "Pagine HTML, SVG e archivi web",
          "Qualsiasi altro file: vista e modifica esadecimale"]),
    ]

    var body: some View {
        GlassScreen {
            ForEach(groups, id: \.0) { g in
                VStack(alignment: .leading, spacing: 10) {
                    GlassSectionHeading(title: g.0, symbol: g.1)
                    ForEach(g.2, id: \.self) { line in
                        Label(line, systemImage: "checkmark").font(.subheadline)
                    }
                }
                .glassSection()
            }
        }
        .navigationTitle("Formati")
    }
}
