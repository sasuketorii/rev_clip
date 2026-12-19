import AppKit
import XCTest
@testable import Revclip

final class RCOCRBundledTests: XCTestCase {
    func testRoutingRespectsPreferredLanguageManualSelectionAndCorrection() {
        func usesModel(_ language: String, _ preferred: [String], correction: Bool = false) -> Bool {
            RCOCRSettings(language: language, correction: correction, preferredLanguages: preferred).usesBundledOCR
        }
        #if arch(arm64)
        XCTAssertTrue(usesModel("auto", ["ja-JP", "en-US"]))
        XCTAssertTrue(usesModel("auto", ["en_US"]))
        XCTAssertTrue(usesModel("ja-en", ["fr-FR"]))
        #else
        XCTAssertFalse(usesModel("ja-en", ["ja-JP"]))
        #endif
        XCTAssertFalse(usesModel("auto", ["fr-FR", "ja-JP"]))
        XCTAssertFalse(usesModel("ja-en", ["ja"], correction: true))
        XCTAssertFalse(usesModel("auto", ["ja"], correction: true))
        XCTAssertFalse(usesModel("ja-JP", ["ja"]))
        XCTAssertFalse(usesModel("unknown", ["ja"]))
    }

    #if arch(arm64)
    @MainActor
    func testPackagedWorkerRecognizesRealPixelsAndRejectsBlank() async throws {
        for (text, language, date) in [("環境設定を開く", "auto", false), ("https://example.com", "ja-en", false),
                                       ("2026-12-19 09:08:07", "auto", true), ("", "auto", false)] {
            let width = date ? 369 : 450, height = date ? 65 : 80
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            (date ? NSColor(srgbRed: 0.12, green: 0.13, blue: 0.15, alpha: 1) : .white).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            let font = date ? NSFont.monospacedSystemFont(ofSize: 28, weight: .regular) : .systemFont(ofSize: 32)
            text.draw(at: CGPoint(x: 20, y: date ? 16 : 20), withAttributes: [
                .font: font, .foregroundColor: date ? NSColor.white : NSColor.black
            ])
            NSGraphicsContext.restoreGraphicsState()
            let image = try XCTUnwrap(bitmap.cgImage)
            let options = RCOCRSettings(language: language, correction: false, preferredLanguages: ["ja-JP"])
            do {
                let result = try await RCOCRWorkerService.shared.recognize(image, settings: options, cancellation: .init())
                XCTAssertFalse(text.isEmpty)
                XCTAssertEqual(result.text, text)
                XCTAssertEqual(result.revision, 6)
                XCTAssertEqual(result.languages, ["ja", "en"])
            } catch RCOCRError.noText {
                XCTAssertTrue(text.isEmpty)
            }
        }
    }
    #endif
}
