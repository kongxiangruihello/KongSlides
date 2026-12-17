import Foundation
import XCTest
@testable import KongSlides

final class LargePresentationTests: XCTestCase {
    func testImportBeyondFormerSlideLimit() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        let slides = (1...501).map { Slide.titleSlide("第 \($0) 页", subtitle: "课堂") }
        try PowerPoint.write(Deck(slides: slides), to: url)
        let deck = try PowerPoint.read(url, prepareImage: { $0 }).deck
        XCTAssertEqual(deck.slides.count, 501)
        XCTAssertEqual(deck.slides.last?.importReport?.sourcePage, 501)
        XCTAssertTrue(deck.slides.last?.objects.contains { $0.text == "第 501 页" } == true)
    }

    func testImportLimits() {
        XCTAssertEqual(PowerPoint.maxImportedSlides, 5_000)
        XCTAssertEqual(PowerPoint.maxNonVideoReadBytes, 1_610_612_736)
    }
}
