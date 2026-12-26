import Foundation

/// Formati riconosciuti (contenitori e flussi compressi).
enum ArchiveFormat: String, CaseIterable, Identifiable, Codable {
    case zip, rar, sevenZip, tar, iso, cpio, ar, appleArchive, cab, lha, xar, rpm, warc
    case gzip, bzip2, xz, lzma, lz4, zlib, unixCompress, brotli, lzfse, zstd, lzip, pbzx

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .rar: return "RAR"
        case .sevenZip: return "7-Zip"
        case .tar: return "TAR"
        case .iso: return "Immagine ISO"
        case .cpio: return "CPIO"
        case .ar: return "AR / DEB"
        case .appleArchive: return "Apple Archive"
        case .cab: return "Cabinet (CAB)"
        case .lha: return "LHA / LZH"
        case .xar: return "XAR / PKG"
        case .rpm: return "Pacchetto RPM"
        case .warc: return "Archivio web WARC"
        case .gzip: return "GZip"
        case .bzip2: return "BZip2"
        case .xz: return "XZ"
        case .lzma: return "LZMA"
        case .lz4: return "LZ4"
        case .zlib: return "Zlib"
        case .unixCompress: return "Unix compress (.Z)"
        case .brotli: return "Brotli"
        case .lzfse: return "LZFSE"
        case .zstd: return "Zstandard"
        case .lzip: return "LZIP"
        case .pbzx: return "PBZX (Apple)"
        }
    }

    /// Flussi che comprimono un singolo file (spesso un TAR).
    var isStream: Bool {
        switch self {
        case .gzip, .bzip2, .xz, .lzma, .lz4, .zlib, .unixCompress, .brotli, .lzfse, .zstd, .lzip, .pbzx: return true
        default: return false
        }
    }

    var symbol: String {
        switch self {
        case .zip: return "doc.zipper"
        case .rar, .sevenZip: return "archivebox.fill"
        case .iso: return "opticaldisc.fill"
        case .tar, .cpio, .ar, .cab, .lha, .xar, .rpm: return "shippingbox.fill"
        case .warc: return "globe"
        case .appleArchive: return "apple.logo"
        default: return "arrow.down.right.and.arrow.up.left"
        }
    }

    // MARK: Riconoscimento

    /// Estensioni gestite (in minuscolo, anche composte).
    static let extensionMap: [String: ArchiveFormat] = [
        "zip": .zip, "zipx": .zip, "jar": .zip, "war": .zip, "ear": .zip, "apk": .zip, "aab": .zip, "xapk": .zip,
        "ipa": .zip, "epub": .zip, "cbz": .zip, "xpi": .zip, "crx": .zip, "odt": .zip, "ods": .zip, "odp": .zip,
        "docx": .zip, "xlsx": .zip, "pptx": .zip, "pages": .zip, "numbers": .zip, "key": .zip, "kmz": .zip,
        "sketch": .zip, "vsix": .zip, "nupkg": .zip, "whl": .zip, "appx": .zip, "msix": .zip, "mcpack": .zip,
        "mcworld": .zip, "usdz": .zip, "3mf": .zip,
        "docm": .zip, "xlsm": .zip, "pptm": .zip, "dotx": .zip, "xltx": .zip, "potx": .zip, "vsdx": .zip, "odg": .zip,
        "apks": .zip, "apkm": .zip, "mcaddon": .zip, "mctemplate": .zip, "appxbundle": .zip, "msixbundle": .zip,
        "ipsw": .zip, "idml": .zip, "pk3": .zip, "pk4": .zip, "love": .zip, "conda": .zip, "egg": .zip,
        "oxt": .zip, "kra": .zip, "ora": .zip, "alfredworkflow": .zip, "sublime-package": .zip, "z01": .zip,
        "rar": .rar, "cbr": .rar, "r00": .rar,
        "7z": .sevenZip, "cb7": .sevenZip,
        "tar": .tar, "cbt": .tar, "gem": .tar, "ova": .tar, "pax": .tar,
        "cab": .cab, "msu": .cab,
        "lha": .lha, "lzh": .lha,
        "xar": .xar, "pkg": .xar, "xip": .xar,
        "rpm": .rpm, "srpm": .rpm,
        "warc": .warc,
        "iso": .iso, "cdr": .iso,
        "cpio": .cpio,
        "ar": .ar, "a": .ar, "deb": .ar, "udeb": .ar, "ipk": .ar,
        "aar": .appleArchive, "yaa": .appleArchive,
        "gz": .gzip, "tgz": .gzip, "gzip": .gzip, "taz": .unixCompress, "svgz": .gzip, "cpgz": .gzip,
        "unitypackage": .gzip, "crate": .gzip, "apkg": .zip,
        "bz2": .bzip2, "bz": .bzip2, "tbz": .bzip2, "tbz2": .bzip2, "tb2": .bzip2,
        "xz": .xz, "txz": .xz,
        "lzma": .lzma, "tlz": .lzma,
        "lz4": .lz4,
        "zz": .zlib, "zlib": .zlib,
        "z": .unixCompress,
        "br": .brotli,
        "lzfse": .lzfse,
        "zst": .zstd, "tzst": .zstd, "zstd": .zstd,
        "lz": .lzip,
        "pbzx": .pbzx,
    ]

    static func fromExtension(_ url: URL) -> ArchiveFormat? {
        extensionMap[url.pathExtension.lowercased()]
    }

    /// Riconoscimento dai primi byte del file (più affidabile dell'estensione).
    static func sniff(_ url: URL) -> ArchiveFormat? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 512)) ?? Data()
        let b = [UInt8](head)
        func starts(_ sig: [UInt8], at off: Int = 0) -> Bool {
            b.count >= off + sig.count && Array(b[off..<(off + sig.count)]) == sig
        }
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) || starts([0x50, 0x4B, 0x07, 0x08]) { return .zip }
        if starts([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { return .rar }
        if starts([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
        if starts([0x1F, 0x8B]) { return .gzip }
        if starts([0x42, 0x5A, 0x68]) { return .bzip2 }
        if starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return .xz }
        if starts([0x04, 0x22, 0x4D, 0x18]) { return .lz4 }
        if starts([0x1F, 0x9D]) { return .unixCompress }
        if starts([0x28, 0xB5, 0x2F, 0xFD]) { return .zstd }
        // fotogrammi "saltabili" di Zstandard (pzstd, zstd con indice)
        if b.count >= 4, b[0] & 0xF0 == 0x50, starts([0x2A, 0x4D, 0x18], at: 1) { return .zstd }
        if starts(Array("LZIP".utf8)) { return .lzip }
        if starts(Array("pbzx".utf8)) { return .pbzx }
        if starts(Array("MSCF".utf8)) { return .cab }
        if starts(Array("xar!".utf8)) { return .xar }
        if starts([0xED, 0xAB, 0xEE, 0xDB]) { return .rpm }
        if starts(Array("WARC/".utf8)) { return .warc }
        // LHA: metodo "-lh5-", "-lzs-"… dopo due byte
        if b.count >= 21, b[2] == 0x2D, b[3] == 0x6C, b[4] == 0x68 || b[4] == 0x7A, b[6] == 0x2D { return .lha }
        if starts(Array("!<arch>\n".utf8)) { return .ar }
        if starts(Array("070701".utf8)) || starts(Array("070702".utf8)) || starts(Array("070707".utf8)) || starts([0xC7, 0x71]) || starts([0x71, 0xC7]) { return .cpio }
        if starts(Array("AA01".utf8)) || starts(Array("YAA1".utf8)) || starts(Array("pbze".utf8)) { return .appleArchive }
        if starts(Array("bvx".utf8)) { return .lzfse }
        if starts(Array("ustar".utf8), at: 257) { return .tar }
        // ISO 9660: descrittore a 32 KB
        if (try? h.seek(toOffset: 32769)) != nil, let iso = try? h.read(upToCount: 5), iso == Data("CD001".utf8) { return .iso }
        if b.count >= 2, b[0] == 0x78, [0x01, 0x5E, 0x9C, 0xDA].contains(b[1]) { return .zlib }
        if b.count >= 13, b[0] == 0x5D, b[1] == 0x00, b[2] == 0x00 { return .lzma }
        if b.count >= 512, TarReader.isValidHeader(Data(b[0..<512])) { return .tar }
        return nil
    }

    static func detect(_ url: URL) -> ArchiveFormat? {
        if let s = sniff(url) {
            // i pacchetti Office/iWork sono ZIP: li apre l'anteprima, ma restano esplorabili
            return s
        }
        let ext = url.pathExtension.lowercased()
        if ext == "br" || ext == "lzfse" { return fromExtension(url) }
        return nil
    }
}

/// Voce di un archivio, indipendente dal formato.
struct ArchiveEntry: Identifiable, Hashable {
    let id: Int
    /// Percorso normalizzato con "/" (senza "/" iniziale o finale).
    let path: String
    let isDirectory: Bool
    var isSymlink: Bool = false
    var linkTarget: String? = nil
    var size: Int64
    var compressedSize: Int64? = nil
    var modified: Date? = nil
    var isEncrypted: Bool = false
    var crc: UInt32? = nil
    var method: String? = nil
    var permissions: UInt16? = nil

    var name: String { (path as NSString).lastPathComponent }
    var parentPath: String {
        let p = (path as NSString).deletingLastPathComponent
        return p == "/" ? "" : p
    }

    static func normalize(_ raw: String) -> String {
        var parts: [String] = []
        for comp in raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true) {
            let c = String(comp)
            if c == "." { continue }
            if c == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(c)
        }
        return parts.joined(separator: "/")
    }
}

/// Lettore di archivio comune a tutti i formati.
protocol ArchiveReader: AnyObject {
    var format: ArchiveFormat { get }
    var entries: [ArchiveEntry] { get }
    var comment: String? { get }
    /// Vero se almeno una voce è cifrata (serve la password per estrarla).
    var needsPassword: Bool { get }
    func checkPassword(_ password: String) -> Bool
    /// Vero se conviene leggere le voci nell'ordine in cui compaiono nell'archivio.
    var prefersArchiveOrder: Bool { get }
    /// Il lettore vero e proprio, senza involucri (flussi compressi, archivi divisi).
    var base: ArchiveReader { get }
    /// Estrae il contenuto di una voce (file) in streaming.
    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws
}

extension ArchiveReader {
    var comment: String? { nil }
    var needsPassword: Bool { entries.contains { $0.isEncrypted } }
    func checkPassword(_ password: String) -> Bool { true }
    var prefersArchiveOrder: Bool { false }
    var base: ArchiveReader { self }
    var totalSize: Int64 { entries.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) } }
    var fileCount: Int { entries.filter { !$0.isDirectory }.count }

    func data(of entry: ArchiveEntry, password: String?, limit: Int = 256 << 20) throws -> Data {
        var out = Data()
        try read(entry, password: password, progress: ArchiveProgress()) { chunk in
            out.append(chunk)
            if out.count > limit { throw ArchiveError.io("file troppo grande per l'anteprima") }
        }
        return out
    }
}
