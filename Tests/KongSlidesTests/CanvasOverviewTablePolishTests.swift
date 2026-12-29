import Foundation
import XCTest
@testable import KongSlides

final class CanvasOverviewTablePolishTests: XCTestCase {
    func testCenterAndProportionalResizeHandlesPreserveCenterAndAspectRatio() {
        let base = CGRect(x: 100, y: 200, width: 200, height: 100)

        let rightCenter = ResizeHandle.right.resized(
            base,
            translation: CGSize(width: 30, height: 0),
            proportional: false,
            fromCenter: true
        )
        XCTAssertEqual(rightCenter.midX, base.midX, accuracy: 0.001)
        XCTAssertEqual(rightCenter.width, 260, accuracy: 0.001)
        XCTAssertEqual(rightCenter.height, 100, accuracy: 0.001)

        let cornerProportionalCenter = ResizeHandle.bottomRight.resized(
            base,
            translation: CGSize(width: 50, height: 10),
            proportional: true,
            fromCenter: true
        )
        XCTAssertEqual(cornerProportionalCenter.midX, base.midX, accuracy: 0.001)
        XCTAssertEqual(cornerProportionalCenter.midY, base.midY, accuracy: 0.001)
        XCTAssertEqual(
            cornerProportionalCenter.width / cornerProportionalCenter.height,
            base.width / base.height,
            accuracy: 0.001
        )
        XCTAssertEqual(cornerProportionalCenter.width, 300, accuracy: 0.001)
        XCTAssertEqual(cornerProportionalCenter.height, 150, accuracy: 0.001)
    }

    func testCanvasRotationNormalizationAndFifteenDegreeSnap() {
        XCTAssertEqual(CanvasRotation.normalized(370), 10, accuracy: 0.001)
        XCTAssertEqual(CanvasRotation.normalized(-190), 170, accuracy: 0.001)
        XCTAssertEqual(CanvasRotation.normalized(.nan), 0, accuracy: 0.001)

        let center = CGPoint(x: 200, y: 200)
        let start = CGPoint(x: 200, y: 100) // straight up (-90°)
        // Rotate ~32° clockwise from top: angle = -58°
        let rad = -58.0 * .pi / 180.0
        let current = CGPoint(x: 200 + 100 * cos(rad), y: 200 + 100 * sin(rad))

        let unsnapped = CanvasRotation.angle(
            center: center,
            start: start,
            current: current,
            initial: 0,
            snapFifteenDegrees: false
        )
        XCTAssertEqual(unsnapped, 32.0, accuracy: 0.2)

        let snapped = CanvasRotation.angle(
            center: center,
            start: start,
            current: current,
            initial: 0,
            snapFifteenDegrees: true
        )
        XCTAssertEqual(snapped, 30.0, accuracy: 0.001)
    }

    func testSixWayObjectAlignmentAndSizeMatchingUpdateAttachedConnectors() throws {
        let a = SlideObject(kind: .rectangle, x: 40, y: 50, width: 100, height: 60)
        let b = SlideObject(kind: .rectangle, x: 200, y: 150, width: 160, height: 100)
        var locked = SlideObject(kind: .rectangle, x: 500, y: 500, width: 50, height: 50)
        locked.locked = true

        let connStyle = SlideConnector(
            startAttachment: .init(objectID: a.id, edge: .right),
            endAttachment: .init(objectID: b.id, edge: .left),
            endArrow: .triangle
        )
        let conn = try XCTUnwrap(SlideConnector.object(from: CGPoint(x: 140, y: 80), to: CGPoint(x: 200, y: 200), style: connStyle))

        let ids: Set<UUID> = [a.id, b.id, locked.id]

        var slideLeft = Slide(objects: [a, b, locked, conn])
        slideLeft.alignObjects(ids, alignment: .left)
        XCTAssertEqual(slideLeft.objects[0].x, 40, accuracy: 0.001)
        XCTAssertEqual(slideLeft.objects[1].x, 40, accuracy: 0.001)
        XCTAssertEqual(slideLeft.objects[2].x, 500, accuracy: 0.001)

        var slideRight = Slide(objects: [a, b, locked, conn])
        slideRight.alignObjects(ids, alignment: .right)
        XCTAssertEqual(slideRight.objects[0].x + slideRight.objects[0].width, 360, accuracy: 0.001)
        XCTAssertEqual(slideRight.objects[1].x + slideRight.objects[1].width, 360, accuracy: 0.001)

        var slideCenter = Slide(objects: [a, b, conn])
        slideCenter.alignObjects([a.id, b.id], alignment: .center)
        XCTAssertEqual(slideCenter.objects[0].frame.midX, 200, accuracy: 0.001)
        XCTAssertEqual(slideCenter.objects[1].frame.midX, 200, accuracy: 0.001)

        var slideTop = Slide(objects: [a, b])
        slideTop.alignObjects([a.id, b.id], alignment: .top)
        XCTAssertEqual(slideTop.objects[0].y, 50, accuracy: 0.001)
        XCTAssertEqual(slideTop.objects[1].y, 50, accuracy: 0.001)

        var slideMiddle = Slide(objects: [a, b])
        slideMiddle.alignObjects([a.id, b.id], alignment: .middle)
        XCTAssertEqual(slideMiddle.objects[0].frame.midY, 150, accuracy: 0.001)
        XCTAssertEqual(slideMiddle.objects[1].frame.midY, 150, accuracy: 0.001)

        var slideBottom = Slide(objects: [a, b])
        slideBottom.alignObjects([a.id, b.id], alignment: .bottom)
        XCTAssertEqual(slideBottom.objects[0].y + slideBottom.objects[0].height, 250, accuracy: 0.001)
        XCTAssertEqual(slideBottom.objects[1].y + slideBottom.objects[1].height, 250, accuracy: 0.001)

        var slideSized = Slide(objects: [a, b, conn])
        slideSized.matchObjectSizes([a.id, b.id, conn.id], match: .both, primaryID: b.id)
        XCTAssertEqual(slideSized.objects[0].width, 160, accuracy: 0.001)
        XCTAssertEqual(slideSized.objects[0].height, 100, accuracy: 0.001)
        // Connector attached to `a.right` should have updated its start endpoint to x = 40 + 160 = 200
        let updatedConn = slideSized.objects[2]
        let ends = try XCTUnwrap(updatedConn.connector).endpoints(in: updatedConn.frame)
        XCTAssertEqual(ends.start.x, 200, accuracy: 0.5)
    }

    func testConnectorMagneticSnapAngleConstraintAndRotatedAttachment() throws {
        var rotatedBox = SlideObject(kind: .rectangle, x: 100, y: 100, width: 200, height: 100)
        rotatedBox.pictureAppearance = PictureAppearance(angle: 90)
        // Unrotated center is (200, 150); top midpoint (200, 100) rotated +90° clockwise around (200, 150) -> (250, 150)
        let rotatedTop = SlideConnector.Attachment.Edge.top.point(in: rotatedBox.frame, angle: 90)
        XCTAssertEqual(rotatedTop.x, 250, accuracy: 0.001)
        XCTAssertEqual(rotatedTop.y, 150, accuracy: 0.001)

        let connector = try XCTUnwrap(SlideConnector.object(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 80, y: 80)))
        let hit = SlideConnector.magneticSnap(
            to: CGPoint(x: 244, y: 155),
            among: [rotatedBox, connector],
            excluding: connector.id,
            radius: 22
        )
        XCTAssertEqual(hit?.attachment, .init(objectID: rotatedBox.id, edge: .top))
        XCTAssertEqual(hit?.point.x ?? 0, 250, accuracy: 0.001)

        // Hidden shapes should be ignored by magnetic snap
        XCTAssertNil(SlideConnector.magneticSnap(
            to: CGPoint(x: 244, y: 155),
            among: [rotatedBox, connector],
            excluding: connector.id,
            hidden: [rotatedBox.id],
            radius: 22
        ))

        // Shift 45° angle lock when outside snap radius
        let locked = SlideConnector.snappedEndpoint(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 200, y: 112),
            among: [rotatedBox],
            excluding: connector.id,
            magnetic: false,
            constrainAngle: true
        )
        XCTAssertNil(locked.attachment)
        XCTAssertEqual(locked.point.y, 100, accuracy: 0.001)
        XCTAssertGreaterThan(locked.point.x, 195)
    }

    func testSlideOverviewSectionsAndMultiSlideBatchReorder() {
        var s1 = Slide(section: "导论")
        var s2 = Slide(section: "导论")
        var s3 = Slide(section: "实验方法")
        var s4 = Slide(section: "实验方法")
        var s5 = Slide(section: "结论")
        s1.objects = [SlideObject(text: "P1")]
        s2.objects = [SlideObject(text: "P2")]
        s3.objects = [SlideObject(text: "P3")]
        s4.objects = [SlideObject(text: "P4")]
        s5.objects = [SlideObject(text: "P5")]

        var deck = Deck(slides: [s1, s2, s3, s4, s5])
        XCTAssertTrue(deck.hasNamedSections)
        let sections = deck.overviewSections()
        XCTAssertEqual(sections.map(\.displayTitle), ["导论", "实验方法", "结论"])
        XCTAssertEqual(sections.map { $0.entries.count }, [2, 2, 1])

        // Batch move [s1, s2] onto s4 with adoptSection = true
        let moved = deck.reorderSlides([s1.id, s2.id], primary: s1.id, to: s4.id, adoptSection: true)
        XCTAssertTrue(moved)
        XCTAssertEqual(deck.slides.map(\.id), [s3.id, s4.id, s1.id, s2.id, s5.id])
        XCTAssertEqual(deck.slides[2].section, "实验方法")
        XCTAssertEqual(deck.slides[3].section, "实验方法")
    }

    func testTableDividerResizeMultiCellSelectionMergeAndSplit() {
        var table = SlideTable(
            columns: [100, 100, 100],
            rows: [60, 60, 60],
            cells: (0..<3).flatMap { r in
                (0..<3).map { c in
                    SlideTable.Cell(row: r, column: c, text: "R\(r)C\(c)", fill: (r == 0 && c == 1) ? "EDF2FC" : nil)
                }
            }
        )
        XCTAssertTrue(table.isValid)

        let originalColumnSum = table.columns.reduce(0, +)
        table.resizeDivider(.column, at: 1, delta: 40, totalLength: 300)
        XCTAssertEqual(table.columns.reduce(0, +), originalColumnSum, accuracy: 0.001)
        XCTAssertEqual(table.columns[0], 140, accuracy: 0.001)
        XCTAssertEqual(table.columns[1], 60, accuracy: 0.001)

        // Clamp extreme drag so neither column collapses below minimum width
        table.resizeDivider(.column, at: 1, delta: 900, totalLength: 300)
        XCTAssertGreaterThanOrEqual(table.columns[1], 21.9)
        XCTAssertTrue(table.isValid)

        table.equalizeTracks(.column)
        XCTAssertEqual(table.columns, [1, 1, 1])

        // Non-rectangular L-shape cannot merge
        XCTAssertFalse(table.canMergeCells(["0:0", "0:1", "1:0"]))

        // Rectangular 2x2 region merges cleanly, preserving text and fill
        let region = table.cellsInRegion(from: "0:0", to: "1:1")
        XCTAssertEqual(region, ["0:0", "0:1", "1:0", "1:1"])
        XCTAssertTrue(table.canMergeCells(region))
        let mergedID = table.mergeCells(region)
        XCTAssertEqual(mergedID, "0:0")
        XCTAssertTrue(table.isValid)

        let mergedCell = table.cells.first { $0.id == "0:0" }
        XCTAssertEqual(mergedCell?.rowSpan, 2)
        XCTAssertEqual(mergedCell?.columnSpan, 2)
        XCTAssertEqual(mergedCell?.fill, "EDF2FC")
        XCTAssertTrue(mergedCell?.text.contains("R0C0") == true)
        XCTAssertTrue(mergedCell?.text.contains("R1C1") == true)

        // Selecting across a merged cell expands region automatically
        let expanded = table.cellsInRegion(from: "0:2", to: "1:1")
        XCTAssertTrue(expanded.contains("0:0"))
        XCTAssertEqual(expanded.count, 3) // 0:0 (2x2), 0:2 (1x1), 1:2 (1x1)

        // Split restores individual 1x1 cells
        XCTAssertTrue(table.canSplitCells(["0:0"]))
        table.splitCells(["0:0"])
        XCTAssertTrue(table.isValid)
        XCTAssertEqual(table.cells.count, 9)
        XCTAssertFalse(table.canSplitCells(["0:0"]))
    }

    func testActiveCanvasTransformsAndShapeCatalogPowerPointConnectorInterop() throws {
        let ellipse = SlideShapeCatalog.makeObject(preset: "ellipse", styleIndex: 2, canvas: .widescreen)
        XCTAssertEqual(ellipse.presetShape, "ellipse")
        XCTAssertEqual(ellipse.label, "椭圆")

        let hexagon = SlideShapeCatalog.makeObject(preset: "hexagon", styleIndex: 5, canvas: .widescreen)
        XCTAssertEqual(hexagon.presetShape, "hexagon")
        XCTAssertEqual(hexagon.hollow, true)
        XCTAssertEqual(hexagon.label, "六边形")

        let style = SlideConnector(
            startAttachment: .init(objectID: ellipse.id, edge: .right),
            endAttachment: .init(objectID: hexagon.id, edge: .left),
            endArrow: .triangle
        )
        let connector = try XCTUnwrap(SlideConnector.object(
            from: CGPoint(x: ellipse.frame.maxX, y: ellipse.frame.midY),
            to: CGPoint(x: hexagon.frame.minX, y: hexagon.frame.midY),
            style: style
        ))

        var slide = Slide(objects: [ellipse, hexagon, connector])
        slide.applyCanvasTransform(.rotate(id: ellipse.id, angle: 45))
        XCTAssertEqual(slide.objects[0].pictureAppearance?.angle, 45)
        slide.applyCanvasTransform(.rotate(id: ellipse.id, angle: 0))
        XCTAssertNil(slide.objects[0].pictureAppearance)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        try PowerPoint.write(Deck(slides: [slide]), to: url)

        let imported = try PowerPoint.read(url, prepareImage: { $0 }).deck
        let restoredSlide = try XCTUnwrap(imported.slides.first)
        XCTAssertEqual(restoredSlide.objects.count, 3)
        let restoredEllipse = restoredSlide.objects[0]
        let restoredConnector = restoredSlide.objects[2]
        // Cardinal 4-site preset (ellipse) preserves PowerPoint stCxn attachment, whereas 6-site hexagon falls back to geometric endpoint
        XCTAssertEqual(restoredConnector.connector?.startAttachment?.objectID, restoredEllipse.id)
        XCTAssertNil(restoredConnector.connector?.endAttachment)
    }
}
