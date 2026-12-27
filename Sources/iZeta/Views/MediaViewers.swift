import SwiftUI
import AVKit
import MediaPlayer
import ImageIO
import WebKit

// MARK: Lettore audio e video

/// Riproduzione con coda. L'audio continua uscendo dal visualizzatore e con lo schermo bloccato.
@MainActor
@Observable
final class MediaCenter {
    static let shared = MediaCenter()

    enum RepeatMode: CaseIterable { case off, all, one }

    private(set) var queue: [URL] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var failure: String?
    var repeatMode = RepeatMode.off
    var shuffle = false { didSet { if shuffle != oldValue { reorder() } } }
    var rate: Float = 1 {
        didSet {
            player.defaultRate = rate
            if player.timeControlStatus != .paused { player.rate = rate }
        }
    }
    /// Vero mentre il video è nella finestra Picture in Picture.
    var pictureInPicture = false
    /// Vero mentre il lettore è a schermo: il lettore ridotto non serve.
    var isShown = false

    let player = AVPlayer()
    @ObservationIgnored private var original: [URL] = []
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObserver: NSKeyValueObservation?
    @ObservationIgnored private var commandsReady = false

    var current: URL? { queue.indices.contains(index) ? queue[index] : nil }
    var isVideo: Bool { current.map { FileKind.of($0) == .video } ?? false }

    private init() {
        player.allowsExternalPlayback = true
        observers.append(player.observe(\.timeControlStatus) { [weak self] p, _ in
            let playing = p.timeControlStatus != .paused
            Task { @MainActor in
                self?.isPlaying = playing
                self?.updateNowPlaying()
            }
        })
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor in if let self, item === self.player.currentItem { self.ended() } }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
            let resume = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0).contains(.shouldResume)
            Task { @MainActor in if ended && resume { self?.player.play() } }
        }
    }

    func play(_ url: URL, among urls: [URL]) {
        original = urls
        queue = urls
        index = urls.firstIndex { FileOps.sameLocation($0, url) } ?? 0
        if shuffle { reorder() }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        prepareCommands()
        load()
    }

    func select(_ i: Int) { if queue.indices.contains(i) { index = i; load() } }
    func toggle() { player.timeControlStatus == .paused ? resume() : player.pause() }

    func next() {
        if index + 1 < queue.count { index += 1; load() } else if repeatMode == .all, !queue.isEmpty { index = 0; load() }
    }

    func previous() {
        // come nei lettori di sistema: dopo qualche secondo si torna all'inizio del brano
        if player.currentTime().seconds > 4 || index == 0 { player.seek(to: .zero) } else { index -= 1; load() }
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemObserver = nil
        queue = []
        index = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func resume() {
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
    }

    private func load() {
        guard let url = current else { return }
        failure = nil
        let item = AVPlayerItem(url: url)
        itemObserver = item.observe(\.status) { [weak self] item, _ in
            let failed = item.status == .failed
            Task { @MainActor in
                guard let self, item === self.player.currentItem else { return }
                if failed { self.failure = "iOS non può riprodurre questo formato." }
                self.updateNowPlaying()
            }
        }
        player.replaceCurrentItem(with: item)
        resume()
        updateNowPlaying()
    }

    private func ended() {
        if repeatMode == .one {
            player.seek(to: .zero)
            player.play()
        } else { next() }
    }

    private func reorder() {
        guard let now = current else { return }
        queue = shuffle ? [now] + original.filter { $0 != now }.shuffled() : original
        index = queue.firstIndex(of: now) ?? 0
    }

    private func prepareCommands() {
        guard !commandsReady else { return }
        commandsReady = true
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ body: @escaping @MainActor () -> Void) {
            cmd.addTarget { _ in
                Task { @MainActor in body() }
                return .success
            }
        }
        on(c.playCommand) { [weak self] in self?.resume() }
        on(c.pauseCommand) { [weak self] in self?.player.pause() }
        on(c.togglePlayPauseCommand) { [weak self] in self?.toggle() }
        on(c.nextTrackCommand) { [weak self] in self?.next() }
        on(c.previousTrackCommand) { [weak self] in self?.previous() }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in
                _ = await self?.player.seek(to: CMTime(seconds: t, preferredTimescale: 600))
                self?.updateNowPlaying()
            }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let url = current else { return }
        var info: [String: Any] = [MPMediaItemPropertyTitle: url.deletingPathExtension().lastPathComponent,
                                   MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime().seconds,
                                   MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0]
        if let d = player.currentItem?.duration.seconds, d.isFinite { info[MPMediaItemPropertyPlaybackDuration] = d }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

private struct SystemPlayer: UIViewControllerRepresentable {
    let center: MediaCenter

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let c = AVPlayerViewController()
        c.player = center.player
        c.allowsPictureInPicturePlayback = true
        c.canStartPictureInPictureAutomaticallyFromInline = true
        c.updatesNowPlayingInfoCenter = false
        c.delegate = context.coordinator
        c.view.backgroundColor = .clear
        return c
    }

    func updateUIViewController(_ c: AVPlayerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(center) }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let center: MediaCenter
        init(_ center: MediaCenter) { self.center = center }

        func playerViewControllerWillStartPictureInPicture(_ c: AVPlayerViewController) {
            Task { @MainActor in center.pictureInPicture = true }
        }

        func playerViewControllerDidStopPictureInPicture(_ c: AVPlayerViewController) {
            Task { @MainActor in
                center.pictureInPicture = false
                // finestra chiusa e lettore non più a schermo: un video senza immagine non serve
                if !center.isShown && center.isVideo { center.stop() }
            }
        }
    }
}

struct MediaPlayerView: View {
    let url: URL
    private var center: MediaCenter { MediaCenter.shared }

    var body: some View {
        @Bindable var c = MediaCenter.shared
        ZStack {
            AppGlassBackground()
            VStack(spacing: 14) {
                ZStack {
                    SystemPlayer(center: center)
                    if !center.isVideo {
                        Image(systemName: "music.note").font(.system(size: 72, weight: .light)).foregroundStyle(.secondary).allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .frame(maxHeight: center.queue.count > 1 ? 340 : .infinity)

                if let f = center.failure {
                    GlassErrorText(message: f)
                    NavigationLink("Prova con l'anteprima di iOS") { FileViewer(url: center.current ?? url, forceQuickLook: true) }
                }

                VStack(spacing: 14) {
                    Text(center.current?.lastPathComponent ?? "").font(.system(.headline, design: .rounded, weight: .bold)).lineLimit(2).multilineTextAlignment(.center)
                    HStack(spacing: 30) {
                        Button { c.shuffle.toggle() } label: { Image(systemName: "shuffle").foregroundStyle(c.shuffle ? Color.izetaAccent : .secondary) }
                            .accessibilityLabel("Ordine casuale")
                        Button { center.previous() } label: { Image(systemName: "backward.fill") }.accessibilityLabel("Precedente")
                        Button { center.toggle() } label: { Image(systemName: center.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 34)).frame(width: 44) }
                            .accessibilityLabel(center.isPlaying ? "Pausa" : "Riproduci")
                        Button { center.next() } label: { Image(systemName: "forward.fill") }.accessibilityLabel("Successivo")
                        Button {
                            c.repeatMode = c.repeatMode == .off ? .all : (c.repeatMode == .all ? .one : .off)
                        } label: { Image(systemName: c.repeatMode == .one ? "repeat.1" : "repeat").foregroundStyle(c.repeatMode == .off ? .secondary : Color.izetaAccent) }
                            .accessibilityLabel("Ripeti")
                    }
                    .font(.title2)
                    .buttonStyle(.plain)
                    Picker("Velocità", selection: $c.rate) {
                        ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { Text($0.formatted() + "×").tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                .glassSection()

                if center.queue.count > 1 {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(Array(center.queue.enumerated()), id: \.element) { i, u in
                                Button { center.select(i) } label: {
                                    HStack {
                                        Image(systemName: i == center.index ? "speaker.wave.2.fill" : FileKind.of(u).symbol).frame(width: 24)
                                            .foregroundStyle(i == center.index ? Color.izetaAccent : .secondary)
                                        Text(u.lastPathComponent).font(.subheadline.weight(i == center.index ? .bold : .regular)).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                    }
                                    .padding(.vertical, 8).padding(.horizontal, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .liquidGlassCard(cornerRadius: 22, shadow: false)
                }
            }
            .padding(14)
        }
        .onAppear {
            center.isShown = true
            if center.current.map({ FileOps.sameLocation($0, url) }) != true { center.play(url, among: Self.siblings(of: url)) }
        }
        .onDisappear {
            center.isShown = false
            if center.isVideo && !center.pictureInPicture { center.stop() }
        }
    }

    /// File dello stesso tipo nella stessa cartella, in ordine di nome.
    static func siblings(of url: URL) -> [URL] {
        let kind = FileKind.of(url)
        let all = ((try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { FileKind.of($0) == kind && $0.pathExtension.lowercased() != "svg" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return all.contains { FileOps.sameLocation($0, url) } ? all : [url]
    }
}

/// Lettore ridotto, sopra la barra dei comandi, quando l'audio continua fuori dal visualizzatore.
struct MiniPlayer: View {
    @Environment(LibraryStore.self) private var library
    private var center: MediaCenter { MediaCenter.shared }

    var body: some View {
        if let u = center.current, !center.isShown, !center.isVideo {
            HStack(spacing: 14) {
                Button { library.pendingOpen = u } label: {
                    HStack {
                        Image(systemName: "music.note").foregroundStyle(Color.izetaAccent)
                        Text(u.deletingPathExtension().lastPathComponent).font(.system(.subheadline, design: .rounded, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                Button { center.toggle() } label: { Image(systemName: center.isPlaying ? "pause.fill" : "play.fill").frame(width: 24) }
                Button { center.next() } label: { Image(systemName: "forward.fill") }
                Button { center.stop() } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }.accessibilityLabel("Chiudi il lettore")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .liquidGlassCard(cornerRadius: 22)
            .padding(.horizontal, 14)
        }
    }
}

// MARK: Immagini

/// Galleria delle immagini di una cartella: scorrimento, ingrandimento, sfondo e dati dello scatto.
struct ImageGalleryView: View {
    let url: URL
    @State private var urls: [URL] = []
    @State private var current: URL?
    @State private var details = false
    @AppStorage("galleryBackground") private var background = "auto"

    private static let backgrounds: [(String, String, Color?)] = [("auto", "Automatico", nil), ("black", "Nero", .black), ("gray", "Grigio", Color(white: 0.5)), ("white", "Bianco", .white)]

    var body: some View {
        ZStack {
            if let c = Self.backgrounds.first(where: { $0.0 == background })?.2 { c.ignoresSafeArea() } else { AppGlassBackground() }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(urls, id: \.self) { u in
                        GalleryPage(url: u).containerRelativeFrame([.horizontal, .vertical]).id(u)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
        }
        .navigationTitle(current?.lastPathComponent ?? url.lastPathComponent)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.disabled(position == 0)
                Spacer()
                Menu {
                    Picker("Sfondo", selection: $background) { ForEach(Self.backgrounds, id: \.0) { Text($0.1).tag($0.0) } }
                } label: { Image(systemName: "circle.lefthalf.filled") }
                Text("\(position + 1) di \(max(1, urls.count))").font(.caption).monospacedDigit()
                Button { details = true } label: { Image(systemName: "info.circle") }.accessibilityLabel("Dati dell'immagine")
                if let current { ShareLink(item: current) }
                Spacer()
                Button { step(1) } label: { Image(systemName: "chevron.right") }.disabled(position + 1 >= urls.count)
            }
        }
        .sheet(isPresented: $details) { if let current { ImageDetailsSheet(url: current) } }
        .onAppear {
            guard urls.isEmpty else { return }
            urls = MediaPlayerView.siblings(of: url)
            current = urls.first { FileOps.sameLocation($0, url) }
        }
    }

    private var position: Int { current.flatMap { urls.firstIndex(of: $0) } ?? 0 }
    private func step(_ n: Int) {
        let i = position + n
        if urls.indices.contains(i) { withAnimation { current = urls[i] } }
    }
}

private struct GalleryPage: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image { ZoomableImage(image: image) }
            else if failed { GlassEmptyState(symbol: "photo.badge.exclamationmark", title: "Immagine non leggibile", message: "Prova con «Anteprima di iOS» dal menu.").padding(24) }
            else { ProgressView() }
        }
        .task(id: url) {
            let u = url
            let r = await Task.detached(priority: .userInitiated) { GalleryPage.load(u) }.value
            image = r
            failed = r == nil
        }
        // fuori schermo l'immagine non occupa memoria
        .onDisappear { image = nil }
    }

    nonisolated static func load(_ url: URL) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        func frame(_ i: Int, _ size: Int) -> UIImage? {
            let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                      kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: size]
            return CGImageSourceCreateThumbnailAtIndex(src, i, o as CFDictionary).map { UIImage(cgImage: $0) }
        }
        let count = CGImageSourceGetCount(src)
        let animated = ["gif", "webp", "png", "apng"].contains(url.pathExtension.lowercased())
        if animated, count > 1, count <= 400 {
            // molti fotogrammi: dimensione ridotta perché stanno tutti in memoria
            let size = count > 100 ? 480 : 800
            var frames: [UIImage] = []
            var total = 0.0
            for i in 0..<count {
                guard let f = frame(i, size) else { continue }
                let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
                var delay = 0.1
                for (dict, unclamped, normal) in [(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
                                                  (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
                                                  (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)] {
                    if let d = p?[dict] as? [CFString: Any], let v = d[unclamped] as? Double ?? d[normal] as? Double, v > 0.011 { delay = v }
                }
                // UIImage usa la stessa durata per tutti i fotogrammi: si ripetono quelli più lunghi
                frames += Array(repeating: f, count: max(1, min(50, Int((delay / 0.05).rounded()))))
                total += Double(max(1, min(50, Int((delay / 0.05).rounded())))) * 0.05
            }
            if let a = UIImage.animatedImage(with: frames, duration: total) { return a }
        }
        return frame(0, 4096)
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomView { ZoomView() }
    func updateUIView(_ v: ZoomView, context: Context) { v.show(image) }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        private let picture = UIImageView()
        private var fitted = CGSize.zero

        init() {
            super.init(frame: .zero)
            delegate = self
            minimumZoomScale = 1
            maximumZoomScale = 8
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            picture.contentMode = .scaleAspectFit
            addSubview(picture)
            let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { fatalError("non usato") }

        func show(_ image: UIImage) {
            guard picture.image !== image else { return }
            picture.image = image
            fitted = .zero
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if fitted != bounds.size, let s = picture.image?.size, s.width > 0, s.height > 0, bounds.width > 0 {
                fitted = bounds.size
                zoomScale = 1
                let k = min(bounds.width / s.width, bounds.height / s.height)
                picture.frame = CGRect(x: 0, y: 0, width: s.width * k, height: s.height * k)
                contentSize = picture.frame.size
                // un'immagine piccola deve potersi ingrandire fino a vedere i pixel
                maximumZoomScale = max(8, 4 / k)
            }
            center()
        }

        private func center() {
            let x = max(0, (bounds.width - contentSize.width) / 2), y = max(0, (bounds.height - contentSize.height) / 2)
            contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

        @objc private func doubleTap(_ g: UITapGestureRecognizer) {
            if zoomScale > 1.01 { setZoomScale(1, animated: true) } else {
                let p = g.location(in: picture)
                let w = bounds.width / 3, h = bounds.height / 3
                zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
            }
        }
    }
}

private struct ImageDetailsSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    private var rows: [(String, String)] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return [] }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        var out: [(String, String)] = []
        func add(_ t: String, _ v: Any?, _ format: (Any) -> String = { "\($0)" }) { if let v { out.append((t, format(v))) } }
        if let w = p[kCGImagePropertyPixelWidth], let h = p[kCGImagePropertyPixelHeight] { out.append(("Dimensioni", "\(w) × \(h) pixel")) }
        add("Fotogrammi", CGImageSourceGetCount(src) > 1 ? CGImageSourceGetCount(src) : nil)
        add("Profondità", p[kCGImagePropertyDepth]) { "\($0) bit" }
        add("Modello colore", p[kCGImagePropertyColorModel])
        add("Profilo colore", p[kCGImagePropertyProfileName])
        add("Risoluzione", p[kCGImagePropertyDPIWidth]) { "\($0) DPI" }
        add("Fotocamera", [tiff[kCGImagePropertyTIFFMake], tiff[kCGImagePropertyTIFFModel]].compactMap { $0 as? String }.joined(separator: " ").nilIfEmpty)
        add("Obiettivo", exif[kCGImagePropertyExifLensModel])
        add("Data dello scatto", exif[kCGImagePropertyExifDateTimeOriginal])
        add("Diaframma", exif[kCGImagePropertyExifFNumber]) { "f/\($0)" }
        add("Tempo", exif[kCGImagePropertyExifExposureTime]) { v in
            guard let t = v as? Double, t > 0 else { return "\(v)" }
            return t < 1 ? "1/\(Int((1 / t).rounded())) s" : "\(t.formatted()) s"
        }
        add("ISO", (exif[kCGImagePropertyExifISOSpeedRatings] as? [Any])?.first)
        add("Lunghezza focale", exif[kCGImagePropertyExifFocalLength]) { "\($0) mm" }
        if let la = gps[kCGImagePropertyGPSLatitude], let lo = gps[kCGImagePropertyGPSLongitude] {
            out.append(("Posizione", "\(la) \(gps[kCGImagePropertyGPSLatitudeRef] ?? ""), \(lo) \(gps[kCGImagePropertyGPSLongitudeRef] ?? "")"))
        }
        return out
    }

    var body: some View {
        NavigationStack {
            GlassScreen {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(rows, id: \.0) { r in GlassDetailRow(title: r.0, value: r.1, symbol: "camera.aperture") }
                    if rows.isEmpty { Text("Nessun dato disponibile.").foregroundStyle(.secondary) }
                }
                .glassSection()
            }
            .navigationTitle(url.lastPathComponent).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: Pagine web

/// Pagine HTML, SVG e archivi web. JavaScript è spento: una pagina ricevuta da altri non deve poter leggere i file vicini.
struct WebFileViewer: View {
    let url: URL
    @State private var javascript = false

    var body: some View {
        WebPage(url: url, javascript: javascript)
            .id(javascript)
            .ignoresSafeArea(edges: .bottom)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { javascript.toggle() } label: { Image(systemName: javascript ? "bolt.fill" : "bolt.slash") }
                        .accessibilityLabel(javascript ? "Disattiva JavaScript" : "Attiva JavaScript")
                }
            }
    }

    private struct WebPage: UIViewRepresentable {
        let url: URL
        let javascript: Bool

        func makeUIView(context: Context) -> WKWebView {
            let c = WKWebViewConfiguration()
            c.websiteDataStore = .nonPersistent()
            c.defaultWebpagePreferences.allowsContentJavaScript = javascript
            let v = WKWebView(frame: .zero, configuration: c)
            v.allowsBackForwardNavigationGestures = true
            // con JavaScript acceso la pagina vede solo sé stessa, non il resto della cartella
            v.loadFileURL(url, allowingReadAccessTo: javascript ? url : url.deletingLastPathComponent())
            return v
        }

        func updateUIView(_ v: WKWebView, context: Context) {}
    }
}
