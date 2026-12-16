import CoreGraphics

/// Riconosce il segnaposto che iOS restituisce sui dispositivi reali quando non ha un'icona per
/// il tipo (cartelle, .ipa, .conf…): un quadrato arrotondato grigio, pieno e senza disegno.
///
/// Le misure si fanno sul riquadro della parte visibile, non sull'immagine intera: iOS aggiunge
/// margini trasparenti attorno all'icona. Valori misurati su un iPhone con iOS 27:
/// - segnaposto: proporzione 1,00, copertura 0,94, saturazione 0,01, contrasto 0,10;
/// - icone vere dei documenti (ZIP, YAML, JS): proporzione 0,74 (forma di pagina);
/// - icone delle cartelle e delle app: colorate (saturazione alta).
enum IconAnalysis {
    static func isGenericPlaceholder(_ image: CGImage?) -> Bool {
        guard let image, image.width > 0, image.height > 0 else { return false }
        let side = 64
        var px = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        // proporzioni conservate: un'immagine non quadrata non deve diventare "quadrata"
        let scale = Double(side) / Double(max(image.width, image.height))
        let dw = Double(image.width) * scale, dh = Double(image.height) * scale
        ctx.draw(image, in: CGRect(x: (Double(side) - dw) / 2, y: (Double(side) - dh) / 2, width: dw, height: dh))
        func alpha(_ x: Int, _ y: Int) -> UInt8 { px[(y * side + x) * 4 + 3] }

        // riquadro della parte visibile
        var x0 = side, y0 = side, x1 = -1, y1 = -1
        for y in 0..<side { for x in 0..<side where alpha(x, y) > 128 {
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        } }
        guard x1 > x0, y1 > y0 else { return true }   // immagine vuota
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        let aspect = Double(w) / Double(h)

        var opaque = 0, saturation = 0.0
        var lumas: [Double] = []
        for y in y0...y1 {
            for x in x0...x1 {
                let i = (y * side + x) * 4
                let a = Double(px[i + 3]) / 255
                guard a > 0.5 else { continue }
                opaque += 1
                let r = Double(px[i]) / 255 / a, g = Double(px[i + 1]) / 255 / a, b = Double(px[i + 2]) / 255 / a
                let mx = max(r, g, b), mn = min(r, g, b)
                saturation += mx > 0 ? (mx - mn) / mx : 0
                lumas.append(0.299 * r + 0.587 * g + 0.114 * b)
            }
        }
        guard opaque > 0 else { return true }
        let coverage = Double(opaque) / Double(w * h)
        let meanSat = saturation / Double(opaque)
        let meanL = lumas.reduce(0, +) / Double(lumas.count)
        let spread = (lumas.reduce(0) { $0 + ($1 - meanL) * ($1 - meanL) } / Double(lumas.count)).squareRoot()
        // quadrato (non pagina), pieno, senza colore e senza disegni interni (al più un gradiente)
        return aspect > 0.9 && aspect < 1.1 && coverage > 0.85 && meanSat < 0.08 && spread < 0.16
    }
}
