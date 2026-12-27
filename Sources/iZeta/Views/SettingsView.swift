import SwiftUI
import LocalAuthentication

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @State private var cacheCleared = false
    private var folderColors: FolderColors { FolderColors.shared }

    var body: some View {
        @Bindable var s = settings
        GlassScreen {
            GlassHeroCard(eyebrow: "IZETA", title: "Impostazioni",
                          subtitle: "Versione \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")

            group("Aspetto", "paintpalette.fill") {
                Picker("Aspetto", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Vista a griglia", isOn: $s.gridLayout)
                Toggle("Mostra file nascosti", isOn: $s.showHiddenFiles)
                Toggle("Cartelle in alto", isOn: $s.foldersFirst)
                NavigationLink { BarCustomizeView() } label: {
                    HStack { Text("Barra dei comandi"); Spacer(); GlassChevron() }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            group("Cartelle", "folder.fill") {
                Text("Colore delle cartelle che non hanno un colore proprio. Per una sola cartella: tocca e tieni premuto la cartella › Colore cartella.")
                    .font(.footnote).foregroundStyle(.secondary)
                FolderColorGrid(selected: folderColors.defaultColor) { folderColors.defaultColor = $0 }
                Button(role: .destructive) {
                    let n = folderColors.resetAll(in: Workspace.documents)
                    library.showToast(n == 0 ? "Nessuna cartella con un colore proprio"
                                             : (n == 1 ? "Colore rimosso da 1 cartella" : "Colori rimossi da \(n) cartelle"))
                } label: {
                    Text("Rimuovi i colori delle singole cartelle")
                }
                .font(.subheadline.weight(.semibold))
            }

            group("Estrazione", "arrow.up.bin.fill") {
                Toggle("Estrai in una nuova cartella", isOn: $s.extractIntoFolder)
                Picker("Se un file esiste già", selection: $s.overwrite) {
                    ForEach(ArchiveService.Overwrite.allCases) { Text($0.label).tag($0) }
                }
                .tint(Color.izetaAccent)
                Toggle("Sposta l'archivio nel Cestino dopo l'estrazione", isOn: $s.deleteArchiveAfterExtract)
                Toggle("Apri la cartella dopo l'estrazione", isOn: $s.openFolderAfterExtract)
                Toggle("Ignora file di sistema macOS/Windows", isOn: $s.hideMacJunkInArchives)
            }

            group("Compressione", "archivebox.fill") {
                Picker("Formato predefinito", selection: $s.defaultFormat) {
                    ForEach(CreateFormat.allCases.filter { !$0.singleFileOnly }) { Text($0.label).tag($0) }
                }
                .tint(Color.izetaAccent)
                Picker("Livello di compressione", selection: $s.defaultLevel) {
                    ForEach(CompressionLevel.allCases) { Text($0.label).tag($0) }
                }
                .tint(Color.izetaAccent)
                Toggle("ZIP senza compressione (più veloce)", isOn: $s.storeOnly)
                Picker("Cifratura ZIP", selection: $s.defaultEncryption) {
                    ForEach(ZipWriter.Encryption.allCases) { Text($0.label).tag($0) }
                }
                .tint(Color.izetaAccent)
                Toggle("Escludi file di sistema", isOn: $s.excludeSystemFiles)
            }

            group("Privacy e sicurezza", "lock.shield.fill") {
                Toggle("Blocca con \(biometryName)", isOn: $s.biometricLock)
                Toggle("Ricorda le password degli archivi", isOn: $s.rememberPasswords)
                Button("Dimentica tutte le password", role: .destructive) {
                    PasswordVault.removeAll()
                    library.showToast("Password rimosse")
                }
                .font(.subheadline.weight(.semibold))
                Toggle("Usa il Cestino (30 giorni)", isOn: $s.useTrash)
            }

            group("Spazio", "internaldrive.fill") {
                let cap = Workspace.capacity()
                GlassDetailRow(title: "Disponibile", value: "\(cap.free.byteString) di \(cap.total.byteString)", symbol: "externaldrive")
                Button {
                    Workspace.cleanTemporaryFiles()
                    cacheCleared = true
                } label: {
                    Label(cacheCleared ? "Cache svuotata" : "Svuota cache e file temporanei", systemImage: "sparkles")
                }
                .buttonStyle(LiquidGlassButtonStyle())
                .disabled(cacheCleared)
            }

            group("Informazioni", "info.circle.fill") {
                Text("I file si trovano anche nell'app File, in «Sul mio iPhone › iZeta». Per aprire un archivio da un'altra app usa «Condividi › iZeta» o «Apri con».")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Componenti open source: SWCompression (MIT), UnrarKit (BSD) con UnRAR di Alexander Roshal (licenza UnRAR), PLzmaSDK (MIT) con LZMA SDK di Igor Pavlov, libarchive (BSD), Zstandard (BSD), XZ Utils (0BSD), zlib, SMBClient (MIT), Citadel (MIT) con SwiftNIO, SwiftNIO SSH e Swift Crypto (Apache 2.0), BigInt (MIT).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Impostazioni")
        .onChange(of: settings.biometricLock) { _, on in
            if on { verifyBiometrics() }
        }
    }

    private var biometryName: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "codice"
        }
    }

    private func verifyBiometrics() {
        let ctx = LAContext()
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Attiva il blocco di iZeta") { ok, _ in
            DispatchQueue.main.async { if !ok { settings.biometricLock = false } }
        }
    }

    private func group<C: View>(_ title: String, _ symbol: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            GlassSectionHeading(title: title, symbol: symbol)
            content()
        }
        .glassSection()
    }
}
