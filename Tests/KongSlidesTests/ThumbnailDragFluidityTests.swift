import AppKit
import CoreGraphics
import XCTest
@testable import KongSlides

final class ThumbnailDragFluidityTests: XCTestCase {
    func testSidebarDropSlotResolvesUpperLowerHalvesAndInterCardGapsWithoutNilFlicker() {
        let id0 = UUID()
        let id1 = UUID()
        let id2 = UUID()

        XCTAssertNil(SidebarDropSlot.resolve(at: 40, among: []))

        // Supply cards out of order to verify deterministic sorting by minY.
        let cards = [
            SidebarCardViewportFrame(id: id1, minY: 118, maxY: 218, width: 176),
            SidebarCardViewportFrame(id: id0, minY: 10, maxY: 110, width: 176),
            SidebarCardViewportFrame(id: id2, minY: 226, maxY: 326, width: 176)
        ]

        // Above / upper half of card 0 (midY = 60) -> before card 0
        let topSlot = SidebarDropSlot.resolve(at: 25, among: cards)
        XCTAssertEqual(topSlot, SidebarDropSlot(targetID: id0, after: false, indicatorY: 6))

        // Lower half of card 0 (y = 88 >= 60, < 168) -> before card 1 at gap midpoint 114
        let lowerFirst = SidebarDropSlot.resolve(at: 88, among: cards)
        XCTAssertEqual(lowerFirst, SidebarDropSlot(targetID: id1, after: false, indicatorY: 114))

        // Inside the 8pt gap [110, 118] between card 0 and card 1 -> stays locked on gap midpoint 114 (never nil!)
        let inGap = SidebarDropSlot.resolve(at: 114, among: cards)
        XCTAssertEqual(inGap, SidebarDropSlot(targetID: id1, after: false, indicatorY: 114))

        // Upper half of card 2 (midY = 276) -> before card 2 at gap midpoint 222
        let upperLast = SidebarDropSlot.resolve(at: 245, among: cards)
        XCTAssertEqual(upperLast, SidebarDropSlot(targetID: id2, after: false, indicatorY: 222))

        // Lower half / below card 2 (y >= 276) -> after card 2 at maxY + 4 = 330
        let bottomSlot = SidebarDropSlot.resolve(at: 305, among: cards)
        XCTAssertEqual(bottomSlot, SidebarDropSlot(targetID: id2, after: true, indicatorY: 330))
    }

    @MainActor
    func testAutoScrollVelocityCurveAcceleratesSmoothlyAtTopAndBottomEdges() {
        // Safe center region -> 0 scroll
        XCTAssertEqual(SidebarDragSession.autoScrollDelta(cursorY: 200, viewportHeight: 500), 0)

        // Top edge zone (< 46pt): negative (upward) velocity that accelerates closer to top
        let gentleUp = SidebarDragSession.autoScrollDelta(cursorY: 40, viewportHeight: 500)
        let fastUp = SidebarDragSession.autoScrollDelta(cursorY: 4, viewportHeight: 500)
        let pulledAboveTop = SidebarDragSession.autoScrollDelta(cursorY: -15, viewportHeight: 500)
        XCTAssertLessThan(gentleUp, 0)
        XCTAssertLessThan(fastUp, gentleUp)
        XCTAssertLessThan(pulledAboveTop, fastUp)

        // Bottom edge zone (> 454pt): positive (downward) velocity that accelerates closer to bottom
        let gentleDown = SidebarDragSession.autoScrollDelta(cursorY: 460, viewportHeight: 500)
        let fastDown = SidebarDragSession.autoScrollDelta(cursorY: 496, viewportHeight: 500)
        let pulledBelowBottom = SidebarDragSession.autoScrollDelta(cursorY: 515, viewportHeight: 500)
        XCTAssertGreaterThan(gentleDown, 0)
        XCTAssertGreaterThan(fastDown, gentleDown)
        XCTAssertGreaterThan(pulledBelowBottom, fastDown)
    }

    func testReorderSlidesToSlotSingleMultiBatchAndLargeDeckFastPath() {
        let pages = (1...8).map { Slide.titleSlide("P\($0)", subtitle: "") }
        let ids = pages.map(\.id)

        // Adjacent no-op: dropping P2 (index 1) BEFORE P3 (index 2) keeps exact same order and returns false
        var deck = Deck(slides: pages)
        XCTAssertFalse(deck.reorderSlidesToSlot([ids[1]], primary: ids[1], target: ids[2], after: false))
        XCTAssertEqual(deck.slides.map(\.id), ids)

        // Dropping P2 AFTER P3 moves P2 between P3 and P4
        XCTAssertTrue(deck.reorderSlidesToSlot([ids[1]], primary: ids[1], target: ids[2], after: true))
        XCTAssertEqual(deck.slides.map(\.title), ["P1", "P3", "P2", "P4", "P5", "P6", "P7", "P8"])

        // Multi-slide batch drag: select P2, P5, P7 and drop BEFORE P1
        var batchDeck = Deck(slides: pages)
        let batch: Set<UUID> = [ids[1], ids[4], ids[6]]
        XCTAssertTrue(batchDeck.reorderSlidesToSlot(batch, primary: ids[4], target: ids[0], after: false))
        XCTAssertEqual(batchDeck.slides.map(\.title), ["P2", "P5", "P7", "P1", "P3", "P4", "P6", "P8"])

        // Dropping onto any slide inside the moving selection is rejected safely
        XCTAssertFalse(batchDeck.reorderSlidesToSlot(batch, primary: ids[4], target: ids[1], after: true))

        // Large 2,000-slide deck reorder + SlideDirectory O(1) lookup sanity check
        let largeSlides = (1...2000).map { Slide.titleSlide("Slide \($0)", subtitle: "正文") }
        var largeDeck = Deck(slides: largeSlides)
        let directory = SlideDirectory()
        XCTAssertEqual(directory.position(largeSlides[1715].id, in: largeDeck.slides), 1715)

        let moved = largeDeck.reorderSlidesToSlot(
            [largeSlides[1715].id, largeSlides[1716].id],
            primary: largeSlides[1715].id,
            target: largeSlides[10].id,
            after: false
        )
        XCTAssertTrue(moved)
        XCTAssertEqual(directory.position(largeSlides[1715].id, in: largeDeck.slides), 10)
        XCTAssertEqual(directory.position(largeSlides[1716].id, in: largeDeck.slides), 11)
        XCTAssertEqual(directory.position(largeSlides[10].id, in: largeDeck.slides), 12)
    }

    func testPageThumbnailInputTokenEqualityAndCachedSlideLookup() throws {
        ThumbnailMemoryCache.shared.clear()
        defer { ThumbnailMemoryCache.shared.clear() }

        let imageID = UUID()
        let payload = Data(repeating: 0xAB, count: 64 * 1024)
        var slide = Slide.titleSlide("缩略图测试", subtitle: "")
        slide.speakerNotes = "仅演讲者可见的详细讲稿"
        var imageObj = SlideObject(kind: .image, x: 40, y: 40, width: 320, height: 180, imageID: imageID)
        imageObj.movie = SlideMovie(format: .mp4, bytes: Data([0x01, 0x02, 0x03, 0x04]))
        slide.objects.append(imageObj)

        let deck = Deck(slides: [slide], images: [imageID: payload])
        let inputA = PageThumbnail.Input(slide, in: deck)

        // Speaker notes and embedded movie bytes must not pollute thumbnail equality keys
        var notesEdited = slide
        notesEdited.speakerNotes = "修改后的讲稿不应触发缩略图重绘"
        let inputB = PageThumbnail.Input(notesEdited, in: deck)
        XCTAssertEqual(inputA, inputB)
        XCTAssertNil(inputA.slide.objects.last?.movie)

        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let bitmap = try XCTUnwrap(ctx.makeImage())
        ThumbnailMemoryCache.shared.store(bitmap, digest: "test-digest", input: inputA)

        // Instant O(1) drag ghost lookup by slide ID and full input match
        XCTAssertNotNil(ThumbnailMemoryCache.shared.cachedImage(forSlideID: slide.id))
        XCTAssertNotNil(ThumbnailMemoryCache.shared.matching(inputB))

        // Visual title/object change invalidates matching(input)
        var visualEdited = slide
        visualEdited.objects[0].text = "新标题"
        let inputC = PageThumbnail.Input(visualEdited, in: deck)
        XCTAssertNotEqual(inputA, inputC)
        XCTAssertNil(ThumbnailMemoryCache.shared.matching(inputC))
    }

    @MainActor
    func testSidebarCardsViewportFramesAndPixelAutoScroll() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        final class FlippedDocumentView: NSView {
            override var isFlipped: Bool { true }
        }

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 220, height: 300))
        let docView = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: 220, height: 1200))
        let id0 = UUID()
        let id1 = UUID()
        let card0 = NSView(frame: NSRect(x: 10, y: 12, width: 200, height: 110))
        card0.identifier = NSUserInterfaceItemIdentifier("sidebar-card-" + id0.uuidString)
        let card1 = NSView(frame: NSRect(x: 10, y: 130, width: 200, height: 110))
        card1.identifier = NSUserInterfaceItemIdentifier("sidebar-card-" + id1.uuidString)
        docView.addSubview(card0)
        docView.addSubview(card1)
        scrollView.documentView = docView
        window.contentView = scrollView
        window.contentView?.layoutSubtreeIfNeeded()

        let sidebarCards = SidebarCards()
        sidebarCards.register(card0, for: id0)
        sidebarCards.register(card1, for: id1)

        let initial = try XCTUnwrap(sidebarCards.visibleCardFramesInScrollViewport())
        XCTAssertEqual(initial.cards.count, 2)
        let sorted = initial.cards.sorted { $0.minY < $1.minY }
        XCTAssertEqual(sorted[0].id, id0)
        XCTAssertEqual(sorted[0].minY, 12, accuracy: 1.0)
        XCTAssertEqual(sorted[1].id, id1)
        XCTAssertEqual(sorted[1].minY, 130, accuracy: 1.0)

        // Pixel auto-scroll downward by 60pt shifts card viewport Y upward by 60pt
        XCTAssertTrue(sidebarCards.scrollByPixels(60))
        let afterDown = try XCTUnwrap(sidebarCards.visibleCardFramesInScrollViewport())
        let firstAfterDown = try XCTUnwrap(afterDown.cards.first(where: { $0.id == id0 }))
        XCTAssertEqual(firstAfterDown.minY, -48, accuracy: 1.0)

        // Pixel auto-scroll back upward by 60pt restores original viewport position
        XCTAssertTrue(sidebarCards.scrollByPixels(-60))
        let afterUp = try XCTUnwrap(sidebarCards.visibleCardFramesInScrollViewport())
        let firstAfterUp = try XCTUnwrap(afterUp.cards.first(where: { $0.id == id0 }))
        XCTAssertEqual(firstAfterUp.minY, 12, accuracy: 1.0)
    }
}
