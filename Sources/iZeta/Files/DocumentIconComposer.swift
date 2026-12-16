import CoreGraphics
import CoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Ricrea le icone che l'app File mostra per i tipi senza icona propria, partendo dall'icona ZIP
/// vera di iOS (pagina bianca con la cerniera e la scritta "ZIP"):
/// - `.zipper` (es. .ipa): stessa icona, con l'estensione del file al posto di "ZIP";
/// - `.unknown` (es. .apk, .deb): la cerniera è sostituita da un punto interrogativo.
/// Posizioni e colori sono misurati su un iPhone con iOS 27 (pagina 162×216 px):
/// etichetta alta 0,088 con la base a 0,926; "?" alto 0,315 con la cima a 0,347; grigio 190.
enum DocumentIconComposer {
    enum Style { case zipper, unknown }

    struct FontSpec: Equatable {
        var weight: CGFloat     // come UIFont.Weight (0 = regular, 0,23 = medium, 0,3 = semibold)
        var rounded: Bool
    }
    static let defaultLabelFont = FontSpec(weight: 0.1, rounded: false)
    static let defaultQuestionFont = FontSpec(weight: 0.0, rounded: false)

    static func compose(base: CGImage, label: String, style: Style,
                        labelFont: FontSpec = defaultLabelFont,
                        questionFont: FontSpec = defaultQuestionFont) -> CGImage? {
        let W = base.width, H = base.height
        guard W > 8, H > 8 else { return nil }
        var px = [UInt8](repeating: 0, count: W * H * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let made: CGImage? = px.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(data: raw.baseAddress, width: W, height: H, bitsPerComponent: 8,
                                      bytesPerRow: W * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: W, height: H))
            let p = raw.bindMemory(to: UInt8.self)

            // coordinate di memoria: y = 0 in alto
            func alpha(_ x: Int, _ y: Int) -> Int { Int(p[(y * W + x) * 4 + 3]) }
            func color(_ x: Int, _ y: Int) -> (Double, Double, Double) {
                let i = (y * W + x) * 4
                let a = max(Double(p[i + 3]), 1)
                return (Double(p[i]) / a, Double(p[i + 1]) / a, Double(p[i + 2]) / a)
            }
            func luma(_ c: (Double, Double, Double)) -> Double { 0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2 }

            // riquadro della pagina
            var x0 = W, y0 = H, x1 = -1, y1 = -1
            for y in 0..<H { for x in 0..<W where alpha(x, y) > 128 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            } }
            guard x1 - x0 > 8, y1 - y0 > 8 else { return nil }
            let pw = Double(x1 - x0 + 1), ph = Double(y1 - y0 + 1)
            func X(_ f: Double) -> Int { x0 + Int((f * pw).rounded()) }
            func Y(_ f: Double) -> Int { y0 + Int((f * ph).rounded()) }

            // colore della pagina riga per riga, a sinistra (lontano da cerniera, scritta e piega)
            let refX = X(0.10)
            func pageColor(_ y: Int) -> (Double, Double, Double) {
                var s = (0.0, 0.0, 0.0)
                for dx in 0..<3 { let c = color(refX + dx, y); s = (s.0 + c.0, s.1 + c.1, s.2 + c.2) }
                return (s.0 / 3, s.1 / 3, s.2 / 3)
            }
            /// riquadro dei pixel più scuri della pagina nella zona data
            func darkBox(_ fx0: Double, _ fx1: Double, _ fy0: Double, _ fy1: Double, _ th: Double)
                -> (Int, Int, Int, Int)? {
                var a = Int.max, b = Int.max, c = -1, d = -1
                for y in max(y0, Y(fy0))...min(y1, Y(fy1)) {
                    let ref = luma(pageColor(y))
                    for x in max(x0, X(fx0))...min(x1, X(fx1)) where alpha(x, y) > 200 {
                        if ref - luma(color(x, y)) > th { a = min(a, x); b = min(b, y); c = max(c, x); d = max(d, y) }
                    }
                }
                return c >= 0 ? (a, b, c, d) : nil
            }
            /// Cancella il riquadro ricostruendo la pagina: la pagina di iOS ha un gradiente in diagonale
            /// (più scura verso la piega), quindi ogni pixel prende il colore della colonna di sinistra
            /// alla sua riga più la variazione della riga sotto il riquadro alla sua colonna.
            func erase(_ box: (Int, Int, Int, Int), pad: Int) {
                let bx0 = max(x0 + 1, box.0 - pad), bx1 = min(x1 - 1, box.2 + pad)
                let by0 = max(y0, box.1 - pad), by1 = min(y1 - 1, box.3 + pad)
                guard bx1 >= bx0, by1 >= by0 else { return }
                let lx = max(x0 + 1, bx0 - 2), ly = min(y1 - 1, by1 + 2)
                func avg(_ pts: [(Int, Int)]) -> (Double, Double, Double) {
                    var s = (0.0, 0.0, 0.0)
                    for (x, y) in pts { let c = color(x, y); s = (s.0 + c.0, s.1 + c.1, s.2 + c.2) }
                    let n = Double(pts.count)
                    return (s.0 / n, s.1 / n, s.2 / n)
                }
                let left = (by0...by1).map { y in avg([(lx, y), (max(x0 + 1, lx - 1), y)]) }
                let below = (bx0...bx1).map { x in avg([(x, ly), (x, min(y1 - 1, ly + 1))]) }
                let corner = avg([(lx, ly), (max(x0 + 1, lx - 1), ly)])
                for y in by0...by1 {
                    let l = left[y - by0]
                    for x in bx0...bx1 {
                        let b = below[x - bx0]
                        let c = (l.0 + b.0 - corner.0, l.1 + b.1 - corner.1, l.2 + b.2 - corner.2)
                        let i = (y * W + x) * 4
                        let a = Double(p[i + 3])
                        p[i] = UInt8(max(0, min(255, (c.0 * a).rounded())))
                        p[i + 1] = UInt8(max(0, min(255, (c.1 * a).rounded())))
                        p[i + 2] = UInt8(max(0, min(255, (c.2 * a).rounded())))
                    }
                }
            }

            // scritta "ZIP": riquadro e colore (il pixel più scuro)
            let pad = max(1, Int((pw * 0.012).rounded(.up)))
            let found = darkBox(0.08, 0.92, 0.78, 0.97, 0.06)
            let lb = found ?? (X(0.39), Y(0.842), X(0.61), Y(0.926))
            var ink = (190.0 / 255, 190.0 / 255, 191.0 / 255)
            if found != nil {
                var best = 2.0
                for y in lb.1...lb.3 { for x in lb.0...lb.2 {
                    let c = color(x, y); let l = luma(c)
                    if l < best { best = l; ink = c }
                } }
            }
            erase(lb, pad: pad)
            let inkColor = CGColor(colorSpace: space, components: [ink.0, ink.1, ink.2, 1])!

            // coordinate di disegno: y = 0 in basso
            func cgY(_ memY: Double) -> CGFloat { CGFloat(Double(H) - memY) }

            if style == .unknown {
                // via la cerniera (resta la piega in alto a destra)
                if let zb = darkBox(0.22, 0.59, 0.0, 0.58, 0.08) { erase(zb, pad: pad) }
                let top = Double(y0) + 0.347 * ph, height = 0.315 * ph
                drawGlyphs("?", spec: questionFont, color: inkColor, in: ctx,
                           centerX: Double(x0) + pw / 2, bottom: cgY(top + height), height: height, maxWidth: pw)
            }
            // estensione al posto di "ZIP", stessa altezza e stessa base
            let capH = Double(lb.3 - lb.1 + 1)
            // centrata come la scritta originale (il pixel i copre [i, i+1), da qui il +1)
            let labelCenter = found != nil ? Double(lb.0 + lb.2 + 1) / 2 : Double(x0) + pw / 2
            drawGlyphs(label, spec: labelFont, color: inkColor, in: ctx,
                       centerX: labelCenter, bottom: cgY(Double(lb.3) + 1), height: capH,
                       maxWidth: pw * 0.80)
            return ctx.makeImage()
        }
        return made
    }

    /// Disegna il testo con il riquadro dei glifi alto `height`, centrato e appoggiato su `bottom`.
    private static func drawGlyphs(_ text: String, spec: FontSpec, color: CGColor, in ctx: CGContext,
                                   centerX: Double, bottom: CGFloat, height: Double, maxWidth: Double) {
        guard !text.isEmpty, height > 1 else { return }
        func line(_ size: CGFloat) -> CTLine {
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font(size: size, spec: spec),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        }
        // la posizione del testo non fa parte dello stato grafico: dopo un disegno resta avanzata e
        // sposterebbe le misure seguenti
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        // dimensione tale che il riquadro dei glifi sia alto quanto richiesto
        var size = CGFloat(height) * 1.4
        for _ in 0..<4 {
            let b = CTLineGetImageBounds(line(size), ctx)
            guard b.height > 0 else { break }
            size *= CGFloat(height) / b.height
        }
        var l = line(size)
        var b = CTLineGetImageBounds(l, ctx)
        if b.width > CGFloat(maxWidth) {          // estensioni lunghe: si riduce per farle stare
            size *= CGFloat(maxWidth) / b.width
            l = line(size); b = CTLineGetImageBounds(l, ctx)
        }
        ctx.saveGState()
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: CGFloat(centerX) - b.width / 2 - b.minX, y: bottom - b.minY)
        CTLineDraw(l, ctx)
        ctx.restoreGState()
        ctx.textPosition = .zero
    }

    static func font(size: CGFloat, spec: FontSpec) -> CTFont {
        #if canImport(UIKit)
        var f = UIFont.systemFont(ofSize: size, weight: UIFont.Weight(spec.weight))
        if spec.rounded, let d = f.fontDescriptor.withDesign(.rounded) { f = UIFont(descriptor: d, size: size) }
        return unsafeBitCast(f, to: CTFont.self)
        #else
        var f = NSFont.systemFont(ofSize: size, weight: NSFont.Weight(spec.weight))
        if spec.rounded, let d = f.fontDescriptor.withDesign(.rounded) { f = NSFont(descriptor: d, size: size) ?? f }
        return unsafeBitCast(f, to: CTFont.self)
        #endif
    }
}
