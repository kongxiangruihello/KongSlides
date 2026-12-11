import XCTest
@testable import KongSlides

final class ParagraphPanelTests: XCTestCase {
    func testMovieSize() {
        XCTAssertFalse(SlideMovie.accepts(0))
        XCTAssertTrue(SlideMovie.accepts(193 * 1024 * 1024))
        XCTAssertTrue(SlideMovie.accepts(1_073_741_824))
        XCTAssertFalse(SlideMovie.accepts(1_073_741_825))
    }

    func testParagraphSelectionAndRoundTrip() throws {
        var item = SlideObject(text: "甲\n乙\n丙")
        item.formatParagraphs(in: [4..<4]) { _, p in p.alignment = .right }
        var draft = ParagraphDraft(item.paragraphStyles[1])
        draft.before = 8
        draft.indent = .hanging
        draft.depth = 1
        draft.spacing = .fixed
        draft.height = 32
        draft.wrap = true
        draft.customTabs = true
        draft.tabs = 2
        draft.changes = [\.before, \.indent, \.depth, \.spacing, \.height, \.wrap, \.customTabs, \.tabs]
        item.formatParagraphs(in: [2..<5]) { _, p in draft.apply(to: &p) }
        XCTAssertEqual(item.paragraphStyles[0], SlideParagraph())
        XCTAssertEqual(item.paragraphStyles[2].alignment, .right)
        var deck = Deck()
        deck.slides[0].objects = [item]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        try PowerPoint.write(deck, to: url)
        let reopened = try PowerPoint.read(url, prepareImage: { $0 }).deck
        let obj = try XCTUnwrap(reopened.slides[0].objects.first)
        let p = try XCTUnwrap(obj.paragraphStyles.dropFirst().first)
        XCTAssertEqual(p.before, 8, accuracy: 0.01)
        XCTAssertEqual(p.firstLine, -ParagraphDraft.cm, accuracy: 0.01)
        XCTAssertEqual(p.left, ParagraphDraft.cm, accuracy: 0.01)
        XCTAssertEqual(p.lineHeight ?? 0, 32, accuracy: 0.01)
        XCTAssertEqual(p.tabInterval ?? 0, 2 * ParagraphDraft.cm, accuracy: 0.01)
        XCTAssertEqual(p.breakWords, true)
    }
}
