import Foundation
import XCTest
@testable import KongSlides

final class LargeDeckWorkflowTests: XCTestCase {
    func testFindDoesNotFilterAdjacentPagesAndMovieCacheRestores() throws {
        var pages = (1...100).map { Slide.titleSlide("第 \($0) 页", subtitle: "讲义") }
        pages[4].speakerNotes = "孔子"
        pages[20].speakerNotes = "孔子"
        pages[70].speakerNotes = "孔子"
        let directory = SlideDirectory()
        let matches = directory.matching(pages, filter: .all, search: "孔子")
        XCTAssertEqual(directory.findTarget(in: matches, current: pages[18].id, direction: 1), pages[20].id)
        XCTAssertEqual(directory.findTarget(in: matches, current: pages[24].id, direction: -1), pages[20].id)
        let poster = UUID()
        let movie = SlideMovie(format: .mp4, bytes: Data(repeating: 3, count: 1024))
        pages[20].objects.append(SlideObject(kind: .image, imageID: poster, movie: movie))
        let deck = Deck(slides: pages, images: [poster: Data([1, 2, 3])])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DeckStorage(folder: root)
        try store.write(deck, groupPages: true)
        XCTAssertEqual(try store.load(), deck)
    }

    func testGroupedCacheRoundTripAndCorruption() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pages = (1...2300).map { Slide.titleSlide("第 \($0) 页", subtitle: "课件") }
        let deck = Deck(slides: pages)
        let store = DeckStorage(folder: root)
        try store.write(deck, groupPages: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(files.count, 36 + 3)
        let start = OpenTiming.now
        let restored = try store.load()
        print("2300-page cache load seconds", OpenTiming.now - start)
        XCTAssertEqual(restored, deck)
        let hash = try XCTUnwrap(files.first { $0 != "current" })
        try Data([0]).write(to: root.appendingPathComponent(hash), options: .atomic)
        XCTAssertThrowsError(try store.load())
    }

    func testWholeDeckFindCyclesThroughMatchingPagesAndCitations() {
        var slides = (1...2300).map { Slide.titleSlide("第 " + String($0), subtitle: "") }
        slides[1].speakerNotes = "孔子与孔子弟子"
        slides[2299].hiddenInShow = true
        slides[2299].citation = SlideCitation(quotation: "学而时习之", commentary: "孔子", source: "论语")
        let directory = SlideDirectory()
        slides[1].section = "导论"
        slides[2].section = "导论"
        XCTAssertEqual(directory.chapterStarts(in: slides).map(\.id), [slides[1].id])
        slides[2].section = "正文"
        XCTAssertEqual(directory.chapterStarts(in: slides).map(\.id), [slides[1].id, slides[2].id])
        let matches = directory.matching(slides, filter: .all, search: "孔子")
        XCTAssertEqual(matches.map { $0.id }, [slides[1].id, slides[2299].id])
        XCTAssertEqual(FindPage.target(in: matches, current: slides[1].id, direction: -1), slides[2299].id)
        XCTAssertEqual(FindPage.target(in: matches, current: slides[2299].id, direction: 1), slides[1].id)
        XCTAssertNil(FindPage.target(in: [], current: slides[0].id, direction: 1))
        XCTAssertEqual(directory.matching(slides, filter: .all, search: "论语").count, 1)
        XCTAssertEqual(directory.hit(slides[2299], search: "论语")?.field, "出处")
        slides[2299].citation = nil
        XCTAssertTrue(directory.matching(slides, filter: .all, search: "论语").isEmpty)
    }


    func testPowerPointScaleAndFirstPage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for count in [500, 1000, 2000, 5000] {
            try autoreleasepool {
                let url = root.appendingPathComponent("\(count).pptx")
                let pages = (1...count).map { Slide.titleSlide("第 \($0) 页", subtitle: "中华文明史") }
                try PowerPoint.write(Deck(slides: pages), to: url)
                var completed = 0
                var first: Double?
                let start = OpenTiming.now
                let loaded = try PowerPoint.read(url, progress: { done, _ in completed = done }, firstPage: { page, _, _ in
                    XCTAssertEqual(page.title, "第 1 页")
                    first = OpenTiming.now - start
                }, prepareImage: { $0 }).deck
                XCTAssertEqual(completed, count)
                XCTAssertEqual(loaded.slides.map(\.title), pages.map(\.title))
                let elapsed = OpenTiming.now - start
                let directory = SlideDirectory()
                let searchStart = OpenTiming.now
                XCTAssertEqual(directory.matching(loaded.slides, filter: .all, search: "中华文明史").count, count)
                let search = OpenTiming.now - searchStart
                print("SCALE pages=\(count) firstParsed=\(try XCTUnwrap(first)) import=\(elapsed) search=\(search)")
            }
        }
    }

    func testExactReadBoundaryAndIndependentMovieBudget() {
        var limits = ImportAllowance()
        for _ in 0..<31 {
            XCTAssertEqual(limits.available(maximum: 48 << 20, video: false), 48 << 20)
            limits.consume(48 << 20, video: false)
        }
        limits.consume((48 << 20) - 1, video: false)
        XCTAssertEqual(limits.available(maximum: 65536, video: false), 1)
        limits.consume(1, video: false)
        XCTAssertEqual(limits.available(maximum: 1, video: false), 0)
        XCTAssertEqual(limits.available(maximum: SlideMovie.maxBytes, video: true), SlideMovie.maxBytes)
    }

    func testLegacyRecoveryAndRepeatedReads() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let deck = Deck(slides: (1...100).map { Slide.titleSlide("第 \($0) 页", subtitle: "课件") })
        let url = root.appendingPathComponent("Deck.kongslides")
        try SlidesDocument(deck: deck).writeNative(to: url)
        let entry = RecoveryEntry(id: UUID(), url: root, name: "旧版", savedAt: Date())
        XCTAssertEqual(try RecoveryFiles.read(entry), deck)
        for _ in 0..<20 {
            try autoreleasepool {
                XCTAssertEqual(try SlidesDocument.readNative(url).deck, deck)
            }
        }
    }

    func testChunkedNativeSaveReadableByLegacyDecoder() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".kongslides")
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID()
        let bytes = Data(repeating: 255, count: 768 * 1024 + 2)
        let video = SlideMovie(format: .mov, bytes: Data(repeating: 29, count: 1_048_577))
        let slide = Slide(objects: [SlideObject(kind: .image, imageID: id, movie: video)])
        var deck = Deck(slides: [slide], images: [id: bytes])
        for revision in 1...2 {
            deck.slides[0].speakerNotes = "KongSlides-素材 \(revision)"
            try SlidesDocument(deck: deck).writeNative(to: url)
            XCTAssertEqual(try JSONDecoder().decode(Deck.self, from: Data(contentsOf: url)), deck)
        }
    }

    func testMappedMovieIndependentOfOriginal() throws {
        let source = Data(repeating: 37, count: 9 << 20)
        let copy = try LargeMedia.fileBacked(source)
        XCTAssertEqual(copy, source)
    }

    func testIndexTracksEditsAndMoves() {
        let directory = SlideDirectory()
        var slides = [Slide.titleSlide("孔子", subtitle: "论语"), Slide.titleSlide("孟子", subtitle: "大学")]
        let id = slides[0].id
        XCTAssertEqual(directory.matching(slides, filter: .all, search: "孔子").first?.id, id)
        slides.reverse()
        XCTAssertEqual(directory.position(id, in: slides), 1)
        slides[1].objects[0].text = "荀子"
        XCTAssertTrue(directory.matching(slides, filter: .all, search: "孔子").isEmpty)
        slides[1].speakerNotes = "孔子"
        XCTAssertEqual(directory.matching(slides, filter: .all, search: "孔子").count, 1)
        XCTAssertEqual(directory.hit(slides[1], search: "孔子")?.field, "讲稿")
    }

    func testRecoveryUsesSharedAssetsAndRejectsCorruption() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DeckStorage(folder: root)
        let revision = DeckStorage.Revision()
        let bytes = Data(repeating: 41, count: 65536)
        let id = UUID()
        let movie = SlideMovie(format: .mp4, bytes: bytes)
        let object = SlideObject(kind: .image, imageID: id, movie: movie)
        var deck = Deck(slides: [Slide(objects: [object]), Slide(objects: [object])], images: [id: Data([1,2,3])])
        try store.write(deck, revision: revision)
        let asset = root.appendingPathComponent(LargeMedia.digest(bytes))
        let stamp = try XCTUnwrap(NativeDocumentStamp(at: asset))
        deck.slides[1].speakerNotes = "修改讲稿"
        try store.write(deck, revision: revision)
        XCTAssertEqual(NativeDocumentStamp(at: asset), stamp)
        XCTAssertEqual(try store.load(), deck)
        try Data([0]).write(to: asset, options: .atomic)
        XCTAssertThrowsError(try store.load())
    }

    func testPNGReuseAndAudit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGOUt0piYGBgYmBgYGBgAAAIqwC/4jgdqwAAAABJRU5ErkJggg=="))
        let a = UUID(), b = UUID()
        let deck = Deck(slides: [Slide(objects: [SlideObject(kind: .image, imageID: a),
                                                 SlideObject(kind: .image, imageID: b)])], images: [a: bytes, b: bytes])
        try PowerPoint.write(deck, to: url)
        let restored = try PowerPoint.readForEditor(url).deck
        XCTAssertEqual(restored.images.count, 1)
        XCTAssertEqual(restored.images.values.first, bytes)
        let audit = ClassroomExport.checkPowerPoint(deck, at: url)
        XCTAssertEqual(audit.checkedPages, 1)
        XCTAssertTrue(audit.differences.isEmpty)
    }
}
