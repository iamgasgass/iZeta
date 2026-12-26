import SwiftUI
import LocalAuthentication

@main
struct iZetaApp: App {
    @State private var settings = AppSettings()
    @State private var library = LibraryStore()

    init() {
        Workspace.cleanTemporaryFiles()
        #if DEBUG
        DebugSeed.runIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(library)
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    Task { await library.receive(url) }
                }
        }
    }
}

extension LibraryStore {
    /// File ricevuto da un'altra app ("Apri con iZeta", condivisione, app File).
    func receive(_ url: URL) async {
        let insideDocs = FileOps.isInside(url, Workspace.documents)
        if insideDocs && !url.path.contains("/Inbox/") {
            pendingOpen = url
            return
        }
        do {
            let imported = try FileOps.importExternal(url, into: Workspace.documents, move: url.path.contains("/Inbox/"))
            try? FileManager.default.removeItem(at: Workspace.inbox)
            refresh()
            pendingOpen = imported
            showToast("Importato: \(imported.lastPathComponent)")
        } catch {
            errorMessage = "Impossibile importare il file: \(error.localizedDescription)"
        }
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @State private var selection: Int = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-StartTab"), i + 1 < args.count, let n = Int(args[i + 1]) { return n }
        #endif
        return 0
    }()
    @State private var locked = UserDefaults.standard.bool(forKey: "biometricLock")
    @State private var filesPath = NavigationPath()

    var body: some View {
        @Bindable var library = library
        ZStack {
            AppGlassBackground()

            TabView(selection: $selection) {
                NavigationStack(path: $filesPath) {
                    BrowserView(folder: Workspace.documents)
                        .navigationDestination(for: URL.self) { url in
                            DestinationView(url: url)
                        }
                }
                .tabItem { Label("File", systemImage: "folder.fill") }
                .tag(0)

                NavigationStack { HomeView(open: openInFiles) }
                    .tabItem { Label("Recenti", systemImage: "clock.fill") }
                    .tag(1)

                NavigationStack { ToolsView() }
                    .tabItem { Label("Strumenti", systemImage: "wand.and.stars") }
                    .tag(2)

                NavigationStack { SettingsView() }
                    .tabItem { Label("Impostazioni", systemImage: "slider.horizontal.3") }
                    .tag(3)
            }
            .tint(Color.izetaAccent)

            if let op = library.operation {
                OperationHUD(operation: op)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(5)
            }

            if let toast = library.toast {
                VStack {
                    Spacer()
                    GlassStatusPill(title: toast, symbol: "checkmark.circle.fill")
                        .padding(.bottom, 96)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
                .zIndex(6)
            }

            if locked {
                LockScreen { locked = false }
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .animation(.spring(duration: 0.35), value: library.operation?.id)
        .animation(.spring(duration: 0.35), value: library.toast)
        .alert("Errore", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
        .onAppear {
            AppAppearance.apply(appearance)
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-OpenFile"), i + 1 < args.count {
                library.pendingOpen = Workspace.documents.appendingPathComponent(args[i + 1])
            }
            #endif
        }
        .onChange(of: appearance) { _, v in AppAppearance.apply(v) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && settings.biometricLock { locked = true }
        }
        .onChange(of: library.pendingOpen) { _, url in
            guard let url else { return }
            library.pendingOpen = nil
            openInFiles(url)
        }
    }

    /// Apre un file o una cartella nella scheda File, ricostruendo il percorso.
    private func openInFiles(_ url: URL) {
        selection = 0
        var path = NavigationPath()
        let rel = Workspace.relativePath(url.deletingLastPathComponent())
        if !rel.isEmpty && !rel.hasPrefix("/") {
            var cur = Workspace.documents
            for comp in rel.split(separator: "/") {
                cur = cur.appendingPathComponent(String(comp), isDirectory: true)
                path.append(cur)
            }
        }
        path.append(url)
        filesPath = path
        library.noteOpened(url)
    }
}

/// Destinazione di navigazione: cartella, archivio o documento.
struct DestinationView: View {
    let url: URL

    var body: some View {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        if isDir {
            BrowserView(folder: url)
        } else if ArchiveService.isArchiveContent(url) {
            ArchiveView(url: url)
        } else {
            FileViewer(url: url)
        }
    }
}

/// Pannello di avanzamento in vetro con annullamento.
struct OperationHUD: View {
    let operation: RunningOperation

    var body: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                GlassSectionHeading(title: operation.title,
                                    subtitle: operation.detail.isEmpty ? "Preparazione…" : operation.detail,
                                    symbol: operation.symbol)
                ProgressView(value: operation.fraction)
                    .tint(Color.izetaAccent)
                HStack {
                    Text("\(Int(operation.fraction * 100))%")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Annulla") { operation.progress.cancel() }
                        .buttonStyle(LiquidGlassButtonStyle())
                        .frame(width: 140)
                }
            }
            .glassSection()
            .frame(maxWidth: 420)
            .padding(28)
        }
    }
}

/// Schermata di blocco con Face ID / Touch ID / codice.
struct LockScreen: View {
    var unlocked: () -> Void
    @State private var failed = false

    var body: some View {
        ZStack {
            AppGlassBackground()
            VStack(spacing: 22) {
                Image("AppMark")
                    .resizable()
                    .frame(width: 96, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                Text("iZeta è bloccata")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                if failed {
                    Text("Autenticazione non riuscita.").font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    authenticate()
                } label: {
                    Label("Sblocca", systemImage: "faceid")
                }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .frame(maxWidth: 260)
            }
            .padding(30)
        }
        .onAppear(perform: authenticate)
    }

    private func authenticate() {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            unlocked()
            return
        }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Sblocca i tuoi file") { ok, _ in
            DispatchQueue.main.async {
                if ok { unlocked() } else { failed = true }
            }
        }
    }
}
