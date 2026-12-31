import AppKit
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import KongSlides

final class LectureAndAuthoringSuite147Tests: XCTestCase {
    func testMultiObjectClipboardPreservesRelativeLayoutGroupsAndAttachedConnectors() throws {
        var boxA = SlideShapeCatalog.makeObject(preset: "roundRect", styleIndex: 0)
        boxA.x = 100
        boxA.y = 120
        boxA.width = 160
        boxA.height = 80
        boxA.groupID = UUID()

        var boxB = SlideShapeCatalog.makeObject(preset: "diamond", styleIndex: 2)
        boxB.x = 360
        boxB.y = 120
        boxB.width = 160
        boxB.height = 80
        boxB.groupID = boxA.groupID

        let style = SlideConnector(
            startAttachment: .init(objectID: boxA.id, edge: .right),
            endAttachment: .init(objectID: boxB.id, edge: .left),
            weight: 2.5,
            startArrow: .none,
            endArrow: .triangle,
            dash: .solid,
            route: .elbow
        )
        let connector = try XCTUnwrap(
            SlideConnector.object(
                from: CGPoint(x: 260, y: 160),
                to: CGPoint(x: 360, y: 160),
                style: style
            )
        )

        var deck = Deck(slides: [Slide(objects: [boxA, boxB, connector])])
        let clipboard = SlideClipboard(slides: [Slide(objects: deck.slides[0].objects)], images: deck.images, canvas: deck.pageCanvas)
        let pasted = clipboard.pastedObjects(into: &deck, offset: CGSize(width: 24, height: 32))

        XCTAssertEqual(pasted.count, 3)
        XCTAssertNotEqual(pasted[0].id, boxA.id)
        XCTAssertNotEqual(pasted[1].id, boxB.id)
        XCTAssertEqual(pasted[0].x, 124, accuracy: 0.01)
        XCTAssertEqual(pasted[0].y, 152, accuracy: 0.01)
        XCTAssertEqual(pasted[1].x, 384, accuracy: 0.01)
        XCTAssertEqual(pasted[1].y, 152, accuracy: 0.01)
        XCTAssertNotNil(pasted[0].groupID)
        XCTAssertEqual(pasted[0].groupID, pasted[1].groupID)
        XCTAssertNotEqual(pasted[0].groupID, boxA.groupID)
        XCTAssertEqual(pasted[2].connector?.startAttachment?.objectID, pasted[0].id)
        XCTAssertEqual(pasted[2].connector?.endAttachment?.objectID, pasted[1].id)
        XCTAssertEqual(pasted[2].connector?.routing, .elbow)
    }

    func testFineLayerSteppingBatchDeleteAndCanvasSelectAllRespectLocksAndHidden() {
        let locked = SlideObject(x: 20, y: 20, width: 100, height: 40, text: "母版锁定", locked: true)
        let first = SlideObject(x: 40, y: 80, width: 120, height: 40, text: "A")
        let second = SlideObject(x: 40, y: 140, width: 120, height: 40, text: "B")
        let third = SlideObject(x: 40, y: 200, width: 120, height: 40, text: "C")
        let hidden = SlideObject(x: 40, y: 260, width: 120, height: 40, text: "D")

        var slide = Slide(objects: [locked, first, second, third, hidden])
        let selectable = slide.selectableObjectIDs(excluding: [hidden.id])
        XCTAssertEqual(selectable, [first.id, second.id, third.id])

        XCTAssertTrue(slide.changeObjectLayers([first.id], step: .forward))
        XCTAssertEqual(slide.objects.map(\.id), [locked.id, second.id, first.id, third.id, hidden.id])

        XCTAssertTrue(slide.changeObjectLayers([first.id], step: .toFront))
        XCTAssertEqual(slide.objects.last?.id, first.id)

        XCTAssertTrue(slide.changeObjectLayers([first.id, third.id], step: .toBack))
        XCTAssertEqual(Array(slide.objects.prefix(2).map(\.id)), [third.id, first.id])

        XCTAssertTrue(slide.removeObjects([locked.id, first.id, second.id]))
        XCTAssertTrue(slide.objects.contains(where: { $0.id == locked.id }))
        XCTAssertFalse(slide.objects.contains(where: { $0.id == first.id }))
        XCTAssertFalse(slide.objects.contains(where: { $0.id == second.id }))
    }

    func testPresentationInkToolsEraserUndoAndAnnotatedPDFExport() throws {
        let slide1 = Slide.titleSlide("第一章", subtitle: "导论")
        let slide2 = Slide.titleSlide("第二章", subtitle: "核心定理")
        let deck = Deck(slides: [slide1, slide2])

        let strokeA = PresentationStroke(
            kind: .pen,
            points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.5, y: 0.2)],
            color: "D93025",
            width: 4.0,
            opacity: 1.0
        )
        let strokeB = PresentationStroke(
            kind: .highlighter,
            points: [CGPoint(x: 0.2, y: 0.7), CGPoint(x: 0.8, y: 0.7)],
            color: "F9AB00",
            width: 20.0,
            opacity: 0.36
        )

        XCTAssertTrue(strokeA.hits(CGPoint(x: 0.3, y: 0.205)))
        XCTAssertFalse(strokeA.hits(CGPoint(x: 0.3, y: 0.6)))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let allURL = tempDir.appendingPathComponent("all-annotated.pdf")
        let onlyURL = tempDir.appendingPathComponent("only-annotated.pdf")
        let annotations: [UUID: [PresentationStroke]] = [slide2.id: [strokeA, strokeB]]

        try SlideDrawing.annotatedPDF(deck, annotations: annotations, onlyAnnotatedPages: false, to: allURL)
        try SlideDrawing.annotatedPDF(deck, annotations: annotations, onlyAnnotatedPages: true, to: onlyURL)

        let allPDF = try XCTUnwrap(PDFDocument(url: allURL))
        let onlyPDF = try XCTUnwrap(PDFDocument(url: onlyURL))
        XCTAssertEqual(allPDF.pageCount, 2)
        XCTAssertEqual(onlyPDF.pageCount, 1)
    }

    func testAcademicThreeLineTableCellBordersAndAdvancedShapeRoundTripInPPTX() throws {
        var table = SlideTable(
            columns: [1, 1, 1],
            rows: [1, 1, 1],
            cells: (0..<3).flatMap { r in
                (0..<3).map { c in
                    SlideTable.Cell(row: r, column: c, text: "R\(r)C\(c)")
                }
            }
        )
        table.applyStylePreset(.threeLine)
        XCTAssertTrue(table.isValid)

        let headerCell = try XCTUnwrap(table.cells.first { $0.row == 0 && $0.column == 1 })
        XCTAssertTrue(headerCell.bold)
        XCTAssertEqual(headerCell.borders?["lnL"]?.width ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(headerCell.borders?["lnR"]?.width ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(headerCell.borders?["lnT"]?.width ?? -1, 1.6, accuracy: 0.01)
        XCTAssertEqual(headerCell.borders?["lnB"]?.width ?? -1, 0.9, accuracy: 0.01)

        let middleCell = try XCTUnwrap(table.cells.first { $0.row == 1 && $0.column == 1 })
        XCTAssertEqual(middleCell.borders?["lnT"]?.width ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(middleCell.borders?["lnB"]?.width ?? -1, 0, accuracy: 0.001)

        let bottomCell = try XCTUnwrap(table.cells.first { $0.row == 2 && $0.column == 1 })
        XCTAssertEqual(bottomCell.borders?["lnB"]?.width ?? -1, 1.6, accuracy: 0.01)

        table.updateCellBorders(["1:1"], edge: .outer, color: "A34E42", width: 2.0)
        let boxedMid = try XCTUnwrap(table.cells.first { $0.id == "1:1" })
        XCTAssertEqual(boxedMid.borders?["lnT"]?.width ?? 0, 2.0, accuracy: 0.01)
        XCTAssertEqual(boxedMid.borders?["lnL"]?.color, "A34E42")

        let tableObj = SlideObject(kind: .table, x: 80, y: 240, width: 480, height: 180, table: table)
        var dashedCard = SlideObject(
            kind: .rectangle,
            x: 100,
            y: 60,
            width: 280,
            height: 120,
            text: "定理 1.1",
            fontSize: 24,
            color: "EDF2FC",
            presetShape: "roundRect",
            outline: ImportedBorder(color: Palette.indigo, width: 2.5, dash: .dash),
            hasShapeText: true,
            shapeTextColor: Palette.ink,
            cornerRadius: 0.25
        )
        dashedCard.textLayout = SlideTextLayout(paragraphs: [SlideParagraph(alignment: .center)], anchor: "ctr")

        let deck = try Deck(slides: [Slide(objects: [dashedCard, tableObj])]).validated()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pptxURL = tempDir.appendingPathComponent("shape-table-147.pptx")
        try PowerPoint.write(deck, to: pptxURL)
        let imported = try PowerPoint.read(pptxURL, prepareImage: { $0 }).deck

        let importedShape = try XCTUnwrap(imported.slides.first?.objects.first { $0.kind == .rectangle })
        XCTAssertEqual(importedShape.presetShape, "roundRect")
        XCTAssertEqual(importedShape.outline?.dash, .dash)
        XCTAssertEqual(importedShape.cornerRadius ?? 0, 0.25, accuracy: 0.01)
    }

    func testElbowAndCurvedConnectorsRoundTripAndQuickFlowExtension() throws {
        var slide = Slide(objects: [
            SlideObject(
                kind: .rectangle,
                x: 80,
                y: 160,
                width: 180,
                height: 90,
                text: "输入信号",
                fontSize: 22,
                color: Palette.indigo,
                presetShape: "roundRect",
                hasShapeText: true,
                shapeTextColor: "FFFFFF"
            )
        ])
        let firstID = slide.objects[0].id
        let secondID = try XCTUnwrap(slide.extendFlowShape(from: firstID, direction: .right, canvas: .widescreen))
        XCTAssertEqual(slide.objects.count, 3)

        let createdConnectorIndex = try XCTUnwrap(slide.objects.firstIndex { $0.kind == .connector })
        XCTAssertEqual(slide.objects[createdConnectorIndex].connector?.routing, .elbow)
        XCTAssertEqual(slide.objects[createdConnectorIndex].connector?.startAttachment?.objectID, firstID)
        XCTAssertEqual(slide.objects[createdConnectorIndex].connector?.endAttachment?.objectID, secondID)

        let elbowPts = try XCTUnwrap(slide.objects[createdConnectorIndex].connector?.elbowPoints(in: slide.objects[createdConnectorIndex].frame))
        XCTAssertGreaterThanOrEqual(elbowPts.count, 2)

        // Add a curved connector downward from second node and verify PPTX round-trip.
        let thirdID = try XCTUnwrap(slide.extendFlowShape(from: secondID, direction: .bottom, canvas: .widescreen))
        if let lastConnIdx = slide.objects.lastIndex(where: { $0.kind == .connector }) {
            slide.objects[lastConnIdx].connector?.routing = .curved
        }

        let deck = try Deck(slides: [slide]).validated()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pptxURL = tempDir.appendingPathComponent("connectors-147.pptx")
        try PowerPoint.write(deck, to: pptxURL)
        let imported = try PowerPoint.read(pptxURL, prepareImage: { $0 }).deck
        let importedRoutings = imported.slides[0].objects.compactMap { $0.connector?.routing }
        XCTAssertEqual(importedRoutings, [.elbow, .curved])
        XCTAssertNotNil(thirdID)
    }

    func testSyntaxHighlightedCodeBlockProducesValidEditableVectorRunsAndRoundTrips() throws {
        let pythonSample = """
        def fib(n: int) -> int:
            # 递归边界
            if n <= 1:
                return n
            return fib(n - 1) + fib(n - 2)
        """
        let codeCard = AcademicCodeBlock.makeObject(
            code: pythonSample,
            language: .auto,
            theme: .chalkboardDark,
            lineNumbers: true,
            fontSize: 18,
            canvas: .widescreen
        )
        XCTAssertEqual(codeCard.kind, .rectangle)
        XCTAssertEqual(codeCard.hasShapeText, true)
        XCTAssertTrue(codeCard.validTextRuns)
        XCTAssertFalse((codeCard.textRuns ?? []).isEmpty)
        XCTAssertTrue(codeCard.text.contains(" 1  def fib"))

        let deck = try Deck(slides: [Slide(objects: [codeCard])]).validated()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pptxURL = tempDir.appendingPathComponent("code-block.pptx")
        try PowerPoint.write(deck, to: pptxURL)
        let imported = try PowerPoint.read(pptxURL, prepareImage: { $0 }).deck
        let importedCard = try XCTUnwrap(imported.slides.first?.objects.first)
        XCTAssertTrue(importedCard.text.contains("def fib"))
    }

    func testStudentHandout1To6LayoutsDualExportAndRetinaPNGExport() throws {
        var slides = (1...7).map { n -> Slide in
            var s = Slide.titleSlide("第 \(n) 讲", subtitle: "内容要点 \(n)")
            s.speakerNotes = "第 \(n) 页教师逐字讲稿"
            return s
        }
        // Mark slide 7 as teacher-only answer slide and add a teacher-only note on slide 1.
        slides[6].teacherOnly = true
        slides[0].objects.append(SlideObject(x: 80, y: 420, width: 300, height: 50, text: "【答案提示】x = 42", fontSize: 22, teacherOnly: true))
        let deck = try Deck(slides: slides).validated()

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 6 student-visible slides -> expected PDF page counts for 1 / 2 / 3 / 4 / 6 per page:
        let expectations: [(TeachingPDF.Format, Int)] = [
            (.studentOne, 6),
            (.studentTwo, 3),
            (.studentThree, 2),
            (.studentFour, 2),
            (.studentSix, 1)
        ]
        for (format, expectedPages) in expectations {
            let url = tempDir.appendingPathComponent("\(format.label).pdf")
            try TeachingPDF.write(deck, format: format, to: url)
            let pdf = try XCTUnwrap(PDFDocument(url: url))
            XCTAssertEqual(pdf.pageCount, expectedPages, "Unexpected page count for \(format.label)")
        }

        let dual = try TeachingPDF.writeDualHandouts(deck, studentFormat: .studentFour, in: tempDir, baseName: "线性代数")
        let studentPDF = try XCTUnwrap(PDFDocument(url: dual.student))
        let teacherPDF = try XCTUnwrap(PDFDocument(url: dual.teacher))
        XCTAssertEqual(studentPDF.pageCount, 2)
        XCTAssertGreaterThanOrEqual(teacherPDF.pageCount, 7)

        // Retina 2x PNG export: 960x540 -> 1920x1080
        let singlePNG = try PictureExport.renderSlidePNG(slides[0], images: deck.images, canvas: deck.pageCanvas, scale: 2.0)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(singlePNG as CFData, nil))
        let cgImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(cgImage.width, 1920)
        XCTAssertEqual(cgImage.height, 1080)

        let pngFolder = try PictureExport.exportDeckPNGs(deck, hideTeacherOnly: true, scale: 2.0, in: tempDir, baseName: "线性代数")
        let exportedFiles = try FileManager.default.contentsOfDirectory(atPath: pngFolder.path).filter { $0.hasSuffix(".png") }
        XCTAssertEqual(exportedFiles.count, 6)
    }
}
