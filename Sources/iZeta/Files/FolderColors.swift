import SwiftUI
import UIKit
import Darwin

/// Colori delle cartelle: gli stessi dei tag dell'app File, l'azzurro predefinito, la cartella
/// scura (stile modalità scura) e il viola della cartella dell'icona di iZeta. Ogni colore ha la versione chiara e scura (Assets › Folders).
enum FolderColor: String, CaseIterable, Identifiable {
    case standard, red, orange, yellow, green, blue, purple, gray, dark, izeta

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "Azzurro"
        case .red: return "Rosso"
        case .orange: return "Arancione"
        case .yellow: return "Giallo"
        case .green: return "Verde"
        case .blue: return "Blu"
        case .purple: return "Viola"
        case .gray: return "Grigio"
        case .dark: return "Scuro"
        case .izeta: return "iZeta"
        }
    }

    /// Nome dell'immagine della cartella, vuota o con il foglio (cartella con contenuto).
    func assetName(filled: Bool) -> String { "Folder-\(rawValue)" + (filled ? "-filled" : "") }

    /// Colore del pallino nei menu (come i tag dell'app File).
    var uiColor: UIColor {
        switch self {
        case .standard: return UIColor(red: 0.40, green: 0.71, blue: 0.95, alpha: 1)
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .gray: return .systemGray
        case .dark: return UIColor(red: 0.27, green: 0.27, blue: 0.29, alpha: 1)
        case .izeta: return UIColor(red: 0.47, green: 0.42, blue: 0.95, alpha: 1)
        }
    }

    var color: Color { Color(uiColor) }

    /// Pallino colorato per i menu: le immagini dei menu restano colorate solo se "originali".
    var dot: Image {
        let img = UIImage(systemName: "circle.fill")?.withTintColor(uiColor, renderingMode: .alwaysOriginal)
        return img.map { Image(uiImage: $0) } ?? Image(systemName: "circle.fill")
    }
}

/// Colore predefinito e colori delle singole cartelle.
///
/// Il colore di una cartella è salvato in un attributo esteso della cartella stessa: la segue quando
/// viene rinominata, spostata, copiata o messa nel Cestino, senza elenchi da tenere aggiornati.
@MainActor
@Observable
final class FolderColors {
    static let shared = FolderColors()

    private static let attribute = "com.iamgasgass.izeta.folder-color"
    private static let defaultKey = "folderColor"

    /// Colore delle cartelle senza un colore proprio.
    var defaultColor: FolderColor {
        didSet { UserDefaults.standard.set(defaultColor.rawValue, forKey: Self.defaultKey) }
    }
    /// Cambia a ogni modifica: le viste che mostrano le cartelle si aggiornano.
    private(set) var version = 0
    @ObservationIgnored private var cache: [String: FolderColor?] = [:]

    private init() {
        defaultColor = FolderColor(rawValue: UserDefaults.standard.string(forKey: Self.defaultKey) ?? "") ?? .standard
    }

    /// Colore con cui mostrare la cartella.
    func color(for url: URL) -> FolderColor {
        _ = version
        return explicitColor(for: url) ?? defaultColor
    }

    /// Colore scelto per questa cartella, nil se usa il colore predefinito.
    func explicitColor(for url: URL) -> FolderColor? {
        _ = version
        let path = url.path
        if let hit = cache[path] { return hit }
        let value = Self.read(path)
        cache[path] = .some(value)   // anche "nessun colore" resta in cache
        return value
    }

    /// Imposta il colore della cartella; nil torna al colore predefinito.
    func set(_ color: FolderColor?, for url: URL) {
        let path = url.path
        if let color {
            let bytes = Array(color.rawValue.utf8)
            _ = setxattr(path, Self.attribute, bytes, bytes.count, 0, 0)
        } else {
            _ = removexattr(path, Self.attribute, 0)
        }
        cache.removeAll()
        version &+= 1
    }

    /// Toglie i colori scelti a tutte le cartelle dei documenti (tornano al colore predefinito).
    @discardableResult
    func resetAll(in root: URL) -> Int {
        var count = 0
        let keys: [URLResourceKey] = [.isDirectoryKey]
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) {
            for case let url as URL in e where (try? url.resourceValues(forKeys: Set(keys)))?.isDirectory == true {
                if removexattr(url.path, Self.attribute, 0) == 0 { count += 1 }
            }
        }
        cache.removeAll()
        version &+= 1
        return count
    }

    /// Dopo operazioni fatte fuori dall'app (o non tracciate): rilegge gli attributi.
    func invalidate() {
        cache.removeAll()
        version &+= 1
    }

    private static func read(_ path: String) -> FolderColor? {
        var buffer = [UInt8](repeating: 0, count: 32)
        let n = getxattr(path, attribute, &buffer, buffer.count, 0, 0)
        guard n > 0 else { return nil }
        return FolderColor(rawValue: String(decoding: buffer[0..<n], as: UTF8.self))
    }
}

/// Voci di menu per scegliere il colore di una cartella (con segno di spunta sul colore attuale).
struct FolderColorMenu: View {
    let url: URL
    private var store: FolderColors { FolderColors.shared }

    var body: some View {
        let current = store.explicitColor(for: url)
        Section {
            ForEach(FolderColor.allCases) { c in
                Button { store.set(c, for: url) } label: {
                    if current == c {
                        Label(c.label, systemImage: "checkmark")
                    } else {
                        Label { Text(c.label) } icon: { c.dot }
                    }
                }
            }
        }
        Section {
            Button { store.set(nil, for: url) } label: {
                Label("Predefinito (\(store.defaultColor.label))",
                      systemImage: current == nil ? "checkmark" : "arrow.uturn.backward")
            }
        }
    }
}

/// Voci di menu per scegliere il colore predefinito delle cartelle.
struct DefaultFolderColorMenu: View {
    private var store: FolderColors { FolderColors.shared }

    var body: some View {
        ForEach(FolderColor.allCases) { c in
            Button { store.defaultColor = c } label: {
                if store.defaultColor == c {
                    Label(c.label, systemImage: "checkmark")
                } else {
                    Label { Text(c.label) } icon: { c.dot }
                }
            }
        }
    }
}

/// Griglia di cartelle per scegliere un colore (Impostazioni).
struct FolderColorGrid: View {
    let selected: FolderColor
    let onSelect: (FolderColor) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 14) {
            ForEach(FolderColor.allCases) { c in
                Button { onSelect(c) } label: {
                    VStack(spacing: 4) {
                        Image(c.assetName(filled: false))
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 64, height: 64)
                            .overlay(alignment: .bottomTrailing) {
                                if c == selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 20))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, Color.izetaAccent)
                                        .offset(x: 4, y: -2)
                                }
                            }
                        Text(c.label)
                            .font(.caption.weight(c == selected ? .semibold : .regular))
                            .foregroundStyle(c == selected ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cartelle \(c.label)")
                .accessibilityAddTraits(c == selected ? .isSelected : [])
            }
        }
    }
}
