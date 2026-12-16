import XCTest
import CoreGraphics
import ImageIO
@testable import Engine

/// Ritagli di uno screenshot reale (iPhone, iOS 27): il segnaposto grigio di iOS per cartelle e
/// .ipa deve essere scartato, le icone vere dei documenti no.
final class IconAnalysisTests: XCTestCase {
    private func image(_ name: String) throws -> CGImage {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/device-\(name)", withExtension: "png"))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    func testDevicePlaceholdersAreRejected() throws {
        XCTAssertTrue(IconAnalysis.isGenericPlaceholder(try image("folder")))
        XCTAssertTrue(IconAnalysis.isGenericPlaceholder(try image("ipa")))
    }

    func testRealDocumentIconsAreKept() throws {
        for n in ["zip", "yaml", "js"] {
            XCTAssertFalse(IconAnalysis.isGenericPlaceholder(try image(n)), n)
        }
    }

    func testColoredSquareIconIsKept() throws {
        // icona quadrata colorata (come quella di un'app o di una cartella di sistema)
        let side = 64
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 4, y: 4, width: 56, height: 56))
        XCTAssertFalse(IconAnalysis.isGenericPlaceholder(ctx.makeImage()))
    }
}
