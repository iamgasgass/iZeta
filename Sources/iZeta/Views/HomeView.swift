import SwiftUI
import UniformTypeIdentifiers

/// Recenti, preferiti e spazio occupato.
struct HomeView: View {
    let open: (URL) -> Void
    @Environment(LibraryStore.self) private var library
    @State private var usage: [(FileKind, Int64)] = []
    @State private var libraryBytes: Int64 = 0
    @State private var reordering = false
    @State private var addingFolder = false
    private var external: ExternalFolders { ExternalFolders.shared }

    var body: some View {
        GlassScreen {
            GlassHeroCard(eyebrow: "IZETA", title: "I tuoi file a portata di mano",
                          subtitle: "\(libraryBytes.byteString) nella libreria · \(Workspace.capacity().free.byteString) liberi")

            section("Preferiti", symbol: "star.fill", paths: library.favorites,
                    empty: "Tieni premuto un file o una cartella e scegli «Aggiungi ai preferiti».") {
                if library.favorites.count > 1 { Button("Riordina") { reordering = true }.font(.footnote.weight(.semibold)) }
            }
            folders
            section("Aperti di recente", symbol: "clock.fill", paths: library.recents,
                    empty: "I file che apri compariranno qui.") {
                if !library.recents.isEmpty {
                    Button("Cancella") { library.recents = [] }.font(.footnote.weight(.semibold))
                }
            }

            if !usage.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    GlassSectionHeading(title: "Spazio per tipo", symbol: "chart.pie.fill")
                    ForEach(usage, id: \.0) { kind, bytes in
                        HStack(spacing: 10) {
                            Image(systemName: kind.symbol).foregroundStyle(kind.tint).frame(width: 22)
                            Text(kindName(kind)).font(.subheadline)
                            Spacer()
                            Text(bytes.byteString).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        GeometryReader { g in
                            Capsule().fill(kind.tint.opacity(0.8))
                                .frame(width: max(4, g.size.width * CGFloat(bytes) / CGFloat(max(1, libraryBytes))))
                        }
                        .frame(height: 5)
                    }
                }
                .glassSection()
            }
        }
        .navigationTitle("Recenti")
        .task(id: library.revision) { await computeUsage() }
        .sheet(isPresented: $reordering) { FavoritesOrderSheet() }
        .fileImporter(isPresented: $addingFolder, allowedContentTypes: [.folder]) { r in
            guard case .success(let u) = r else { return }
            do { try external.add(u) } catch { library.errorMessage = error.localizedDescription }
        }
    }

    /// Cartelle dell'app File aperte sul posto.
    private var folders: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                GlassListHeader(title: "Cartelle dell'app File", count: external.folders.count, symbol: "folder.badge.gearshape")
                Button("Aggiungi") { addingFolder = true }.font(.footnote.weight(.semibold))
            }
            if external.folders.isEmpty {
                Text("Aggiungi una cartella di iCloud Drive, di un NAS o di un'altra app per lavorarci senza copiarla.")
                    .font(.subheadline).foregroundStyle(.secondary).glassInset()
            }
            ForEach(external.folders) { f in
                Button { if let u = f.url { open(u) } } label: {
                    HStack(spacing: 13) {
                        GlassIconBadge(symbol: f.url == nil ? "folder.badge.questionmark" : "folder", size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.name).font(.system(.body, design: .rounded, weight: .semibold))
                            if f.url == nil { Text("Non raggiungibile in questo momento").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        GlassChevron()
                    }
                    .glassRow()
                }
                .buttonStyle(.plain)
                .contextMenu { Button(role: .destructive) { external.remove(f) } label: { Label("Togli dall'elenco", systemImage: "minus.circle") } }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, symbol: String, paths: [String], empty: String,
                         @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        let urls = paths.map(Workspace.url(forRelative:)).filter { FileManager.default.fileExists(atPath: $0.path) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                GlassListHeader(title: title, count: urls.count, symbol: symbol)
                trailing()
            }
            if urls.isEmpty {
                Text(empty).font(.subheadline).foregroundStyle(.secondary).glassInset()
            }
            ForEach(urls.prefix(12), id: \.self) { u in
                Button { open(u) } label: { FileRow(item: FileItem.load(u), favorite: library.isFavorite(u)) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func kindName(_ k: FileKind) -> String {
        switch k {
        case .folder: return "Cartelle"
        case .archive: return "Archivi"
        case .image: return "Immagini"
        case .video: return "Video"
        case .audio: return "Audio"
        case .pdf: return "PDF"
        case .document, .spreadsheet, .presentation: return "Documenti Office"
        case .text, .markdown, .code, .json, .csv, .plist: return "Testo e codice"
        case .app: return "App (IPA/APK)"
        case .disk: return "Immagini disco"
        default: return "Altro"
        }
    }

    private func computeUsage() async {
        let result = await Task.detached { () -> ([(FileKind, Int64)], Int64) in
            var map: [String: (FileKind, Int64)] = [:]
            var total: Int64 = 0
            let en = FileManager.default.enumerator(at: Workspace.documents, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey])
            while let u = en?.nextObject() as? URL {
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if v?.isDirectory == true { continue }
                let s = Int64(v?.fileSize ?? 0)
                var k = FileKind.of(u)
                if [.spreadsheet, .presentation].contains(k) { k = .document }
                if [.markdown, .code, .json, .csv, .plist].contains(k) { k = .text }
                if ![.archive, .image, .video, .audio, .pdf, .document, .text, .app, .disk].contains(k) { k = .other }
                let prev = map[k.rawValue]?.1 ?? 0
                map[k.rawValue] = (k, prev + s)
                total += s
            }
            return (map.values.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }, total)
        }.value
        usage = result.0
        libraryBytes = result.1
    }
}

struct FavoritesOrderSheet: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            List {
                ForEach(library.favorites, id: \.self) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text((p as NSString).lastPathComponent)
                        Text(p).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .listRowBackground(Color.glassLine.opacity(0.06))
                }
                .onMove { library.favorites.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { library.favorites.remove(atOffsets: $0) }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background { AppGlassBackground() }
            .navigationTitle("Preferiti")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } } }
        }
    }
}
