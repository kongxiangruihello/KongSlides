import AppKit
import XCTest
@testable import KongSlides

final class CanvasEditingPolish149Tests: XCTestCase {
    func testShiftAxisConstraintAndSmartDuplicateStepAndRepeat() {
        // Shift orthogonal axis constraint
        XCTAssertEqual(
            CanvasDragConstraint.constrain(CGSize(width: 140, height: 18), axisLocked: true),
            CGSize(width: 140, height: 0)
        )
        XCTAssertEqual(
            CanvasDragConstraint.constrain(CGSize(width: -12, height: -95), axisLocked: true),
            CGSize(width: 0, height: -95)
        )
        XCTAssertEqual(
            CanvasDragConstraint.constrain(CGSize(width: 35, height: 42), axisLocked: false),
            CGSize(width: 35, height: 42)
        )

        // Option-drag step repeats on subsequent Cmd+D
        let slideID = UUID()
        let clone1 = UUID()
        let optionMemory = SmartDuplicateMemory(
            slideID: slideID,
            lastPastedIDs: [clone1],
            step: CGSize(width: 240, height: 0),
            pendingCustomStep: false
        )
        XCTAssertEqual(
            SmartDuplicateMemory.nextOffset(memory: optionMemory, currentSlideID: slideID, selectedIDs: [clone1]),
            CGSize(width: 240, height: 0)
        )

        // Cmd+D default step + immediate move learns custom step for next Cmd+D
        let clone2 = UUID()
        var learned = SmartDuplicateMemory(
            slideID: slideID,
            lastPastedIDs: [clone2],
            step: SmartDuplicateMemory.defaultStep,
            pendingCustomStep: true
        )
        learned.recordMove(on: slideID, movedIDs: [clone2], delta: CGSize(width: 182, height: -18))
        XCTAssertEqual(
            SmartDuplicateMemory.nextOffset(memory: learned, currentSlideID: slideID, selectedIDs: [clone2]),
            CGSize(width: 200, height: 0)
        )

        // Different selection falls back to defaultStep
        XCTAssertEqual(
            SmartDuplicateMemory.nextOffset(memory: learned, currentSlideID: slideID, selectedIDs: [UUID()]),
            SmartDuplicateMemory.defaultStep
        )
    }

    func testOptionDragDuplicatePreviewPreservesOriginalsAndRemapsInternalConnectors() throws {
        var boxA = SlideShapeCatalog.makeObject(preset: "roundRect", styleIndex: 0, canvas: .widescreen)
        boxA.x = 80; boxA.y = 120; boxA.width = 160; boxA.height = 80
        var boxB = SlideShapeCatalog.makeObject(preset: "roundRect", styleIndex: 1, canvas: .widescreen)
        boxB.x = 320; boxB.y = 120; boxB.width = 160; boxB.height = 80

        var style = SlideConnector()
        style.startAttachment = .init(objectID: boxA.id, edge: .right)
        style.endAttachment = .init(objectID: boxB.id, edge: .left)
        let connector = try XCTUnwrap(SlideConnector.object(
            from: CGPoint(x: 240, y: 160),
            to: CGPoint(x: 320, y: 160),
            style: style,
            color: Palette.ink
        ))

        var slide = Slide(objects: [boxA, boxB, connector])
        slide.applyDuplicateDragPreview(
            movingIDs: [boxA.id, boxB.id, connector.id],
            delta: CGSize(width: 0, height: 180)
        )

        // Original 3 objects stay intact + 3 preview clones appended
        XCTAssertEqual(slide.objects.count, 6)
        XCTAssertEqual(slide.objects[0].y, 120, accuracy: 0.1)
        XCTAssertEqual(slide.objects[1].y, 120, accuracy: 0.1)
        XCTAssertEqual(slide.objects[3].y, 300, accuracy: 0.1)
        XCTAssertEqual(slide.objects[4].y, 300, accuracy: 0.1)

        // Preview connector is bound to the two preview clone boxes rather than the originals
        let previewLine = try XCTUnwrap(slide.objects[5].connector)
        XCTAssertEqual(previewLine.startAttachment?.objectID, slide.objects[3].id)
        XCTAssertEqual(previewLine.endAttachment?.objectID, slide.objects[4].id)
    }

    func testMagneticResizeSnapsEdgesAndEqualDimensions() {
        let canvasRect = CGRect(x: 0, y: 0, width: 960, height: 540)
        let sibling = CGRect(x: 500, y: 100, width: 240, height: 150)
        let original = CGRect(x: 100, y: 100, width: 200, height: 120)

        // Equal-width & equal-height snap within 6pt tolerance
        let proposedEqual = CGRect(x: 100, y: 100, width: 237, height: 147)
        let equalSnap = CanvasSnap.resize(
            original: original,
            proposed: proposedEqual,
            handle: .bottomRight,
            siblingAnchors: [sibling],
            canvasRect: canvasRect,
            proportional: false,
            fromCenter: false,
            tolerance: 6
        )
        XCTAssertEqual(equalSnap.frame.width, 240, accuracy: 0.01)
        XCTAssertEqual(equalSnap.frame.height, 150, accuracy: 0.01)
        XCTAssertNotNil(equalSnap.guide)
        XCTAssertTrue(equalSnap.guide?.xLabel?.contains("等宽") == true)
        XCTAssertTrue(equalSnap.guide?.yLabel?.contains("等高") == true)

        // Proportional corner resize preserves exact aspect ratio (200:120 = 5:3) when right edge snaps to canvas center 480
        let proposedProp = CGRect(x: 100, y: 100, width: 377, height: 226.2)
        let propSnap = CanvasSnap.resize(
            original: original,
            proposed: proposedProp,
            handle: .bottomRight,
            siblingAnchors: [],
            canvasRect: canvasRect,
            proportional: true,
            fromCenter: false,
            tolerance: 6
        )
        XCTAssertEqual(propSnap.frame.maxX, 480, accuracy: 0.01)
        XCTAssertEqual(propSnap.frame.width, 380, accuracy: 0.01)
        XCTAssertEqual(propSnap.frame.height, 380 * (120.0 / 200.0), accuracy: 0.05)
    }

    func testMultiObjectBoundingBoxResizeScalesFramesFontsAndToolbarPlacement() {
        var textA = SlideObject(kind: .text, x: 100, y: 100, width: 200, height: 60, text: "标题卡片", fontSize: 24)
        textA.formatCharacters(in: [0..<2]) { $0.size = 30 }
        var shapeB = SlideShapeCatalog.makeObject(preset: "rect", styleIndex: 0, canvas: .widescreen)
        shapeB.x = 100; shapeB.y = 200; shapeB.width = 200; shapeB.height = 100

        let ids: Set<UUID> = [textA.id, shapeB.id]
        let objects = [textA, shapeB]
        let initial = MultiObjectResizePlanner.unionFrame(for: ids, in: objects)
        XCTAssertEqual(initial, CGRect(x: 100, y: 100, width: 200, height: 200))

        // Scale 1.5x uniformly with scaleFonts: true
        let target = CGRect(x: 100, y: 100, width: 300, height: 300)
        let snapshots = MultiObjectResizePlanner.scaledSnapshots(
            for: ids,
            in: objects,
            from: initial!,
            to: target,
            scaleFonts: true
        )
        var slide = Slide(objects: objects)
        slide.applyCanvasTransform(.multiResize(primaryID: textA.id, items: snapshots))

        XCTAssertEqual(slide.objects[0].width, 300, accuracy: 0.01)
        XCTAssertEqual(slide.objects[0].height, 90, accuracy: 0.01)
        XCTAssertEqual(slide.objects[0].fontSize, 36, accuracy: 0.1)
        XCTAssertEqual(slide.objects[0].textRuns?.first?.size ?? 0, 45, accuracy: 0.1)
        XCTAssertEqual(slide.objects[1].y, 250, accuracy: 0.01)
        XCTAssertEqual(slide.objects[1].height, 150, accuracy: 0.01)

        // Multi-select toolbar flips below selection when selection is near top canvas edge
        let topBar = CanvasMultiSelectToolbar.placement(
            for: CGRect(x: 100, y: 8, width: 200, height: 80),
            scale: 1.0,
            canvasSize: CGSize(width: 960, height: 540)
        )
        XCTAssertGreaterThan(topBar.y, 88)
    }

    func testDirectCanvasImageDropSingleMultiGridAndInPlaceReplace() {
        var deck = Deck(slides: [Slide()])
        let img1 = LoadedCanvasImage(data: Data([0x89, 0x50, 0x01]), pixelSize: CGSize(width: 400, height: 200), name: "图1")
        let img2 = LoadedCanvasImage(data: Data([0x89, 0x50, 0x02]), pixelSize: CGSize(width: 300, height: 300), name: "图2")

        // Single image drop centers at target point
        let inserted = deck.dropCanvasImages([img1], onto: 0, at: CGPoint(x: 480, y: 270))
        XCTAssertEqual(inserted.count, 1)
        let placed = deck.slides[0].objects[0]
        XCTAssertEqual(placed.frame.midX, 480, accuracy: 1.0)
        XCTAssertEqual(placed.frame.midY, 270, accuracy: 1.0)
        let originalObjectID = placed.id
        let originalAssetID = placed.imageID

        // Preserve rotation appearance when replacing an existing image in-place
        deck.slides[0].objects[0].pictureAppearance = PictureAppearance(angle: 15, opacity: 0.9)
        let replaced = deck.dropCanvasImages([img2], onto: 0, at: CGPoint(x: 480, y: 270), allowInPlaceReplace: true)
        XCTAssertEqual(replaced, [originalObjectID])
        XCTAssertEqual(deck.slides[0].objects.count, 1)
        XCTAssertNotEqual(deck.slides[0].objects[0].imageID, originalAssetID)
        XCTAssertEqual(deck.slides[0].objects[0].pictureAppearance?.angle, 15)

        // Multi-image drop creates non-overlapping grid cells
        let batch = (1...4).map {
            LoadedCanvasImage(data: Data([UInt8($0)]), pixelSize: CGSize(width: 600, height: 400), name: "G\($0)")
        }
        var gridDeck = Deck(slides: [Slide()])
        let gridIDs = gridDeck.dropCanvasImages(batch, onto: 0, at: CGPoint(x: 480, y: 270))
        XCTAssertEqual(gridIDs.count, 4)
        for i in 0..<4 {
            for j in (i + 1)..<4 {
                XCTAssertFalse(gridDeck.slides[0].objects[i].frame.intersects(gridDeck.slides[0].objects[j].frame))
            }
        }
    }

    func testRichTextParagraphSplitAndMergePreservesRunsAndReadingOrder() throws {
        var box = SlideObject(
            kind: .text,
            x: 120,
            y: 100,
            width: 500,
            height: 160,
            text: "第一段重点\n第二段方法\n第三段结论",
            fontSize: 24
        )
        // Format first paragraph red & bold, third paragraph blue
        box.formatCharacters(in: [0..<5]) {
            $0.bold = true
            $0.color = "D62637"
        }
        box.formatCharacters(in: [12..<17]) {
            $0.color = "2257BC"
        }

        var slide = Slide(objects: [box])
        XCTAssertTrue(slide.canSplitTextBoxByParagraphs(box.id))
        let splitIDs = slide.splitTextBoxByParagraphs(box.id, canvas: .widescreen)
        XCTAssertEqual(splitIDs.count, 3)
        XCTAssertEqual(slide.objects.map(\.text), ["第一段重点", "第二段方法", "第三段结论"])
        XCTAssertLessThan(slide.objects[0].y, slide.objects[1].y)
        XCTAssertLessThan(slide.objects[1].y, slide.objects[2].y)

        // Rich styles survive splitting
        let firstStyles = slide.objects[0].formattingStyles(in: [0..<5])
        XCTAssertTrue(firstStyles.allSatisfy(\.bold))
        XCTAssertEqual(firstStyles.first?.color, "D62637")
        let thirdStyles = slide.objects[2].formattingStyles(in: [0..<5])
        XCTAssertEqual(thirdStyles.first?.color, "2257BC")

        // Scramble z-order, then merge back: reading order (top-to-bottom) must still win
        slide.objects.swapAt(0, 2)
        XCTAssertTrue(slide.canMergeTextBoxes(Set(splitIDs)))
        let mergedID = try XCTUnwrap(slide.mergeTextBoxes(Set(splitIDs), canvas: .widescreen))
        XCTAssertEqual(slide.objects.count, 1)
        XCTAssertEqual(slide.objects[0].id, mergedID)
        XCTAssertEqual(slide.objects[0].text, "第一段重点\n第二段方法\n第三段结论")
        XCTAssertEqual(slide.objects[0].formattingStyles(in: [0..<5]).first?.color, "D62637")
        XCTAssertEqual(slide.objects[0].formattingStyles(in: [12..<17]).first?.color, "2257BC")
    }

    func testTabFocusCyclingAndObjectLockUnlock() {
        let bottomRight = SlideObject(kind: .text, x: 420, y: 300, width: 180, height: 50, text: "BR")
        let topLeft = SlideObject(kind: .text, x: 80, y: 90, width: 180, height: 50, text: "TL")
        let topRight = SlideObject(kind: .text, x: 420, y: 92, width: 180, height: 50, text: "TR")
        var slide = Slide(objects: [bottomRight, topLeft, topRight])

        // Forward Tab follows visual reading order: TL -> TR -> BR -> TL
        let f1 = slide.nextFocusableObjectID(after: nil, forward: true)
        XCTAssertEqual(f1, topLeft.id)
        let f2 = slide.nextFocusableObjectID(after: f1, forward: true)
        XCTAssertEqual(f2, topRight.id)
        let f3 = slide.nextFocusableObjectID(after: f2, forward: true)
        XCTAssertEqual(f3, bottomRight.id)
        let f4 = slide.nextFocusableObjectID(after: f3, forward: true)
        XCTAssertEqual(f4, topLeft.id)

        // Lock TR: Tab skips locked TR and lockedObjectID(at:) finds it for canvas right-click unlock
        XCTAssertEqual(slide.setObjectsLocked([topRight.id], locked: true), [topRight.id])
        XCTAssertEqual(slide.nextFocusableObjectID(after: topLeft.id, forward: true), bottomRight.id)
        XCTAssertEqual(slide.lockedObjectID(at: CGPoint(x: 450, y: 110)), topRight.id)

        // Unlock all restores TR
        XCTAssertEqual(slide.unlockAllObjects(), [topRight.id])
        XCTAssertEqual(slide.nextFocusableObjectID(after: topLeft.id, forward: true), topRight.id)
    }
}
