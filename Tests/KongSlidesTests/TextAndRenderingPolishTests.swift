import AppKit
import XCTest
@testable import KongSlides

final class TextAndRenderingPolishTests: XCTestCase {
    func testThumbnailMemoryCacheAndPipelineProduceDecodedBitmap() async throws {
        ThumbnailMemoryCache.shared.clear()
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGOUt0piYGBgYmBgYGBgAAAIqwC/4jgdqwAAAABJRU5ErkJggg=="))
        let imageID = UUID()
        let slide = Slide(
            background: "EDF2FC",
            objects: [
                SlideObject(text: "缩略图流畅缓存", fontSize: 32, bold: true),
                SlideObject(kind: .image, x: 100, y: 120, width: 180, height: 120, imageID: imageID)
            ]
        )
        let deck = Deck(slides: [slide], images: [imageID: png])
        let input = PageThumbnail.Input(slide, in: deck)
        XCTAssertNil(ThumbnailMemoryCache.shared.matching(input))

        let cache = SlideImageCache()
        let loaded = await ThumbnailPipeline.loadImage(input, cache: cache)
        let cgImage = try XCTUnwrap(loaded)
        XCTAssertEqual(cgImage.width, 384)
        XCTAssertGreaterThan(cgImage.height, 200)

        let synchronousHit = ThumbnailMemoryCache.shared.matching(input)
        XCTAssertNotNil(synchronousHit)
        XCTAssertTrue(synchronousHit === cgImage)

        var editedDeck = deck
        editedDeck.slides[0].objects[0].replaceText(with: "修改后的新标题")
        let editedInput = PageThumbnail.Input(editedDeck.slides[0], in: editedDeck)
        XCTAssertNil(ThumbnailMemoryCache.shared.matching(editedInput))
    }

    func testZeroBrightnessContrastSkipsCoreImageCopy() throws {
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGOUt0piYGBgYmBgYGBgAAAIqwC/4jgdqwAAAABJRU5ErkJggg=="))
        let original = try XCTUnwrap(SlideDrawing.picture(png))
        let zeroAppearance = PictureAppearance(angle: 15, opacity: 0.85, brightness: 0, contrast: 0)
        let untouched = OfficeDrawing.adjusted(original, zeroAppearance)
        XCTAssertTrue(untouched === original)

        let activeAppearance = PictureAppearance(brightness: 0.2, contrast: -0.1)
        let adjusted = OfficeDrawing.adjusted(original, activeAppearance)
        XCTAssertEqual(adjusted.width, original.width)
        XCTAssertEqual(adjusted.height, original.height)
    }

    func testRichClipboardFragmentPreservesRunsAndListAcrossObjects() {
        var source = SlideObject(text: "重点概念\n次要说明", fontSize: 28, bold: false, color: Palette.ink)
        source.formatCharacters(in: [0..<2]) { run in
            run.bold = true
            run.color = "D62637"
            run.size = 36
            var charStyle = run.characterStyle ?? .init()
            charStyle.highlight = "FFE766"
            run.characterStyle = charStyle
        }
        source.toggleList(in: [0..<source.text.utf16.count], numbered: true)

        let fragment = source.extractRichFragment(in: 0..<source.text.utf16.count)
        XCTAssertEqual(fragment.text, "重点概念\n次要说明")
        XCTAssertEqual(fragment.paragraphs.count, 2)
        XCTAssertTrue(fragment.paragraphs.allSatisfy { $0.hasList(numbered: true) })

        var destination = SlideObject(text: "前缀：", fontSize: 18, bold: false, color: "2257BC",
                                      textLayout: SlideTextLayout(fontName: "Georgia"))
        let caret = destination.insertingRichFragment(fragment, replacing: 3..<3)
        XCTAssertEqual(destination.text, "前缀：重点概念\n次要说明")
        XCTAssertEqual(caret, destination.text.utf16.count)
        XCTAssertTrue(destination.validTextRuns)

        let pastedHighlight = destination.formattingStyles(in: [3..<5])
        XCTAssertEqual(pastedHighlight.first?.bold, true)
        XCTAssertEqual(pastedHighlight.first?.color, "D62637")
        XCTAssertEqual(pastedHighlight.first?.size, 36)
        XCTAssertEqual(pastedHighlight.first?.characterStyle?.highlight, "FFE766")

        let prefixStyle = destination.formattingStyles(in: [0..<3])
        XCTAssertEqual(prefixStyle.first?.color, "2257BC")
        XCTAssertEqual(prefixStyle.first?.size, 18)
    }

    @MainActor
    func testTypingUndoCoalescingAndPunctuationBoundary() {
        let session = EditorFileSession()
        let box = SlideObject(text: "", fontSize: 24)
        let slide = Slide(objects: [box])
        XCTAssertTrue(session.replace(with: Deck(slides: [slide])))

        func flushEvent() {
            if session.undoManager.groupingLevel > 0 {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
            }
        }

        func typeCharacter(_ ch: Character, at time: Double) {
            flushEvent()
            var doc = session.document
            let nextText = doc.deck.slides[0].objects[0].text + String(ch)
            doc.deck.slides[0].objects[0].replaceText(with: nextText)
            let unit = String(ch).utf16.last
            session.armTypingCoalescing(
                key: .typing(objectID: box.id, cellID: nil),
                typedUnit: unit,
                currentLength: nextText.utf16.count,
                timestamp: time
            )
            session.edit(doc)
            flushEvent()
        }

        // Continuous typing burst within 0.85s coalesces into a single Undo action.
        typeCharacter("春", at: 10.00)
        typeCharacter("秋", at: 10.15)
        typeCharacter("繁", at: 10.30)
        typeCharacter("露", at: 10.45)
        XCTAssertEqual(session.document.deck.slides[0].objects[0].text, "春秋繁露")

        session.undoManager.undo()
        XCTAssertEqual(session.document.deck.slides[0].objects[0].text, "")
        session.undoManager.redo()
        flushEvent()
        XCTAssertEqual(session.document.deck.slides[0].objects[0].text, "春秋繁露")

        // Sentence-ending punctuation stays with the current sentence, then breaks before the next sentence.
        typeCharacter("甲", at: 20.00)
        typeCharacter("。", at: 20.20)
        typeCharacter("乙", at: 20.35)
        typeCharacter("丙", at: 20.50)
        XCTAssertEqual(session.document.deck.slides[0].objects[0].text, "春秋繁露甲。乙丙")

        session.undoManager.undo()
        XCTAssertEqual(session.document.deck.slides[0].objects[0].text, "春秋繁露甲。")
        session.undoManager.undo()
        XCTAssertEqual(session.document.deck.slides[0].objects[0].text, "春秋繁露")
    }

    func testStylePreservingFindAndReplaceAcrossTextShapesTablesAndNotes() {
        var richBox = SlideObject(text: "礼乐与政治，再论礼乐传统", fontSize: 24, color: Palette.ink)
        // Bold "与政治" between the two matches of "礼乐".
        richBox.formatCharacters(in: [2..<5]) {
            $0.bold = true
            $0.color = "D62637"
        }

        var shape = SlideObject(kind: .rectangle, x: 80, y: 200, width: 240, height: 90, color: Palette.indigo)
        shape.prepareShapeForTextEditing()
        var shapeRender = shape.asTextRenderObject
        shapeRender.replaceText(with: "形状中的礼乐")
        shape.syncFromTextRenderObject(shapeRender)

        let table = SlideTable(
            columns: [1, 1],
            rows: [1],
            cells: [
                .init(row: 0, column: 0, text: "表格礼乐条目"),
                .init(row: 0, column: 1, text: "对照项")
            ]
        )
        let tableObj = SlideObject(kind: .table, x: 80, y: 320, width: 320, height: 80, table: table)

        let slide = Slide(speakerNotes: "讲稿提及礼乐", objects: [richBox, shape, tableObj])
        var deck = Deck(slides: [slide])

        let shapeHit = SlideSearchHit.first(on: Slide(objects: [shape]), query: "礼乐")
        XCTAssertEqual(shapeHit?.objectID, shape.id)
        XCTAssertEqual(shapeHit?.matchRange, 4..<6)

        let tableHit = SlideSearchHit.first(on: Slide(objects: [tableObj]), query: "礼乐")
        XCTAssertEqual(tableHit?.objectID, tableObj.id)
        XCTAssertEqual(tableHit?.tableCellID, "0:0")
        XCTAssertEqual(tableHit?.matchRange, 2..<4)

        let summary = deck.replaceOccurrences(of: "礼乐", with: "制度礼乐")
        XCTAssertEqual(summary.count, 5)

        let updatedText = deck.slides[0].objects[0]
        XCTAssertEqual(updatedText.text, "制度礼乐与政治，再论制度礼乐传统")
        XCTAssertTrue(updatedText.validTextRuns)
        // "与政治" shifted from 2..<5 to 4..<7 and must retain bold + red color!
        let preservedMid = updatedText.formattingStyles(in: [4..<7])
        XCTAssertEqual(preservedMid.first?.bold, true)
        XCTAssertEqual(preservedMid.first?.color, "D62637")

        XCTAssertEqual(deck.slides[0].objects[1].text, "形状中的制度礼乐")
        XCTAssertEqual(deck.slides[0].objects[2].table?.cells[0].text, "表格制度礼乐条目")
        XCTAssertEqual(deck.slides[0].speakerNotes, "讲稿提及制度礼乐")
    }

    func testShapeEmbeddedTextAndTableGeometryAndPPTXRoundTrip() throws {
        var darkShape = SlideObject(kind: .rectangle, x: 100, y: 120, width: 240, height: 100, color: Palette.indigo)
        darkShape.presetShape = "roundRect"
        darkShape.prepareShapeForTextEditing()
        XCTAssertEqual(darkShape.hasShapeText, true)
        XCTAssertEqual(darkShape.resolvedTextColor, "FFFFFF")
        XCTAssertEqual(darkShape.textLayout?.anchor, "ctr")
        XCTAssertEqual(darkShape.textLayout?.paragraphs.first?.alignment, .center)

        var render = darkShape.asTextRenderObject
        render.replaceText(with: "核心命题")
        darkShape.syncFromTextRenderObject(render)

        var lightShape = SlideObject(kind: .rectangle, x: 380, y: 120, width: 220, height: 100, color: "EDF2FC")
        lightShape.prepareShapeForTextEditing()
        XCTAssertEqual(lightShape.resolvedTextColor, Palette.ink)

        let table = SlideTable(
            columns: [1, 2],
            rows: [1, 1],
            cells: [
                .init(row: 0, column: 0, text: "A1"),
                .init(row: 0, column: 1, text: "B1"),
                .init(row: 1, column: 0, text: "A2"),
                .init(row: 1, column: 1, text: "B2")
            ]
        )
        let b1Rect = try XCTUnwrap(table.cellFrame(for: "0:1", width: 300, height: 100))
        XCTAssertEqual(b1Rect.minX, 100, accuracy: 0.01)
        XCTAssertEqual(b1Rect.width, 200, accuracy: 0.01)
        XCTAssertEqual(table.cellAt(point: CGPoint(x: 150, y: 25), width: 300, height: 100)?.id, "0:1")
        XCTAssertEqual(table.adjacentCellID(from: "0:1", forward: true), "1:0")
        XCTAssertEqual(table.adjacentCellID(from: "1:0", forward: false), "0:1")
        XCTAssertNil(table.adjacentCellID(from: "1:1", forward: true))

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        let deck = Deck(slides: [Slide(objects: [darkShape, SlideObject(kind: .table, x: 100, y: 260, width: 300, height: 100, table: table)])])
        try PowerPoint.write(deck, to: url)
        let audit = ClassroomExport.checkPowerPoint(deck, at: url)
        XCTAssertEqual(audit.differences.count, 0, "Differences: \(audit.differences)")

        let reopened = try PowerPoint.read(url, prepareImage: { $0 }).deck
        let importedShape = try XCTUnwrap(reopened.slides.first?.objects.first)
        XCTAssertEqual(importedShape.kind, .rectangle)
        XCTAssertEqual(importedShape.hasShapeText, true)
        XCTAssertEqual(importedShape.text, "核心命题")
        XCTAssertEqual(importedShape.color, Palette.indigo)
        XCTAssertEqual(importedShape.resolvedTextColor, "FFFFFF")
    }

    func testSoftLineBreakAndAutoFitShrinkRoundTrip() throws {
        var listBox = SlideObject(width: 220, height: 60, text: "第一条主干\u{2028}同段折行说明\n第二条主干", fontSize: 28)
        listBox.toggleList(in: [0..<listBox.text.utf16.count], numbered: true)
        var layout = listBox.textLayout ?? .init()
        layout.autoFit = .shrink
        layout.anchor = "ctr"
        listBox.textLayout = layout

        XCTAssertEqual(listBox.paragraphStyles.count, 2)
        XCTAssertEqual(listBox.paragraphStyles[0].bullet?.marker, "1.")
        XCTAssertEqual(listBox.paragraphStyles[1].bullet?.marker, "2.")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        try PowerPoint.write(Deck(slides: [Slide(objects: [listBox])]), to: url)

        let reopened = try PowerPoint.read(url, prepareImage: { $0 }).deck
        let imported = try XCTUnwrap(reopened.slides.first?.objects.first)
        XCTAssertEqual(imported.text, "第一条主干\u{2028}同段折行说明\n第二条主干")
        XCTAssertEqual(imported.textLayout?.anchor, "ctr")
        XCTAssertLessThan(imported.fontSize, 28, "normAutofit should shrink overflowing text upon import")

        var fixedLayout = SlideTextLayout()
        fixedLayout.autoFit = .fixed
        XCTAssertEqual(fixedLayout.autoFit, .fixed)
        XCTAssertEqual(fixedLayout.autoFit?.rawValue, "none")
    }

    func testMiniToolbarPlacementClampsEdgesAndFlipsNearTop() {
        let canvas = CGSize(width: 960, height: 540)
        // Normal middle selection places toolbar above the selection.
        let normal = CanvasMiniToolbar.placement(
            for: CGRect(x: 40, y: 20, width: 120, height: 30),
            objectOrigin: CGPoint(x: 300, y: 200),
            canvasSize: canvas
        )
        XCTAssertLessThan(normal.y, 220)
        XCTAssertEqual(normal.x, 400, accuracy: 0.5)

        // Selection near top-left edge flips below selection and clamps X away from left clip.
        let topEdge = CanvasMiniToolbar.placement(
            for: CGRect(x: 5, y: 4, width: 60, height: 24),
            objectOrigin: CGPoint(x: 8, y: 10),
            canvasSize: canvas
        )
        XCTAssertGreaterThan(topEdge.y, 38)
        XCTAssertGreaterThanOrEqual(topEdge.x, 6 + CanvasMiniToolbar.defaultSize.width / 2)
    }
}
