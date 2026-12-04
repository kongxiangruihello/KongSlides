import AppKit
import PDFKit
import XCTest
@testable import KongSlides

final class SlideInsertionTests: XCTestCase {
    func testInsertSlidesAfterAnchorAndRetainImportDiagnostics() throws {
        let anchor = Slide(speakerNotes: "当前页")
        let ending = Slide(speakerNotes: "后续页")
        let picture = SlideObject(kind: .image, imageID: UUID())
        let asset = try XCTUnwrap(picture.imageID)
        let report = SlideImportReport(sourceName: "外部.pptx", sourcePage: 1,
                                       diagnostics: [.init(kind: .image, detail: "原图裁切近似", objectID: picture.id)])
        let first = Slide(speakerNotes: "外部讲稿", objects: [picture], importReport: report)
        let second = Slide(speakerNotes: "第二张")
        let incoming = Deck(slides: [first, second], images: [asset: Data([2])])
        var deck = Deck(slides: [anchor, ending], images: [asset: Data([1])])
        XCTAssertEqual(deck.insertPowerPointPages(incoming, named: "外部", after: UUID()), [])
        let ids = deck.insertPowerPointPages(incoming, named: "外部", after: anchor.id)
        XCTAssertEqual(deck.slides.map(\.id), [anchor.id] + ids + [ending.id])
        XCTAssertEqual(deck.slides[1].speakerNotes, "外部讲稿")
        XCTAssertEqual(deck.slides[1].section, "外部")
        XCTAssertEqual(deck.slides[1].importReport?.diagnostics.first?.objectID, deck.slides[1].objects.first?.id)
        XCTAssertNotEqual(deck.slides[1].objects.first?.id, picture.id)
        let remapped = try XCTUnwrap(deck.slides[1].objects.first?.imageID)
        XCTAssertEqual(deck.images[remapped], Data([2]))
        XCTAssertEqual(deck.images[asset], Data([1]))
        _ = try deck.validated()
    }

    func testMergeSelectedSourceObjectsAndKeepTargetSlideMetadata() {
        let current = Slide(section: "本章", background: "123456", speakerNotes: "课堂讲稿", objects: [SlideObject()])
        let imported = Slide(speakerNotes: "源讲稿", objects: [SlideObject(text: "精读材料")])
        var deck = Deck(slides: [current])
        let ids = deck.mergePowerPointPage(imported.id, from: Deck(slides: [imported]), onto: current.id)
        XCTAssertEqual(deck.slides.count, 1)
        XCTAssertEqual(deck.slides[0].id, current.id)
        XCTAssertEqual(deck.slides[0].background, current.background)
        XCTAssertEqual(deck.slides[0].speakerNotes, current.speakerNotes)
        XCTAssertEqual(deck.slides[0].objects.map(\.id), current.objects.map(\.id) + ids)
        XCTAssertEqual(deck.slides[0].objects.last?.text, "精读材料")
    }

    @MainActor
    func testPasteImageAndExportNoncontiguousPagesToPDFAndPPTX() throws {
        let image = try XCTUnwrap(ClassroomExport.image(.titleSlide("图片样本", subtitle: ""), images: [:],
                                                       canvas: .widescreen, longEdge: 1200))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setData(image, forType: .png))
        let pasted = try XCTUnwrap(PhotoStorage.pastedImage(from: pasteboard))
        let printData = try XCTUnwrap(PhotoStorage.png(pasted))
        var deck = Deck(slides: [Slide.titleSlide("第一页", subtitle: ""), Slide.titleSlide("不导出", subtitle: ""),
                                 Slide.titleSlide("第三页", subtitle: "")])
        let id = deck.insertPicture(printData, pixelSize: CGSize(width: pasted.width, height: pasted.height), onto: 2)
        let object = try XCTUnwrap(deck.slides[2].objects.first { $0.id == id })
        XCTAssertEqual(object.width / object.height, Double(pasted.width) / Double(pasted.height), accuracy: 0.001)
        XCTAssertTrue(CGRect(origin: .zero, size: deck.pageCanvas.size).contains(object.frame))
        let selected = deck.selectingPages([deck.slides[2].id, deck.slides[0].id])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appendingPathComponent("selected.pdf")
        let pptx = folder.appendingPathComponent("selected.pptx")
        try SlideDrawing.pdf(selected, includeBackups: true, to: pdf)
        XCTAssertEqual(PDFDocument(url: pdf)?.pageCount, 2)
        try PowerPoint.write(selected, to: pptx)
        let imported = try PowerPoint.read(pptx, prepareImage: { $0 }).deck
        XCTAssertEqual(imported.slides.map(\.title), ["第一页", "第三页"])
        XCTAssertTrue(imported.slides[1].objects.contains { $0.kind == .image })
    }
}
