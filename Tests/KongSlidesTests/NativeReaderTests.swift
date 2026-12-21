import Foundation
import XCTest
@testable import KongSlides

final class NativeReaderTests:XCTestCase {
    func test2298Pages() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        var deck = Deck(slides:[])
        for i in 0..<2298 {
            let id = UUID()
            var page = Slide()
            page.speakerNotes = "授课笔记 \(i) 「引文」 \"slides\":[{}] \\ 𠮷"
            page.objects = [SlideObject(text:"中国近现代思想史 \(i)"),SlideObject(kind:.image,imageID:id)]
            deck.images[id] = Data(repeating:UInt8(i%256),count:49152+i%7)
            deck.slides.append(page)
        }
        try NativeWriter.write(deck,to:url)
        func original() throws -> Deck {
            let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
            return try JSONDecoder().decode(Deck.self,from:bytes).validated()
        }
        for fastFirst in [false,true] {
            for fast in [fastFirst,!fastFirst] {
                try autoreleasepool {
                    let tick = OpenTiming.now
                    let result:Deck
                    if fast {
                        let read = try NativeReader.read(url)
                        result = read.deck
                        let stats = try XCTUnwrap(read.stats)
                        XCTAssertEqual(stats.count,2298)
                        XCTAssertEqual(stats.batches,24)
                        print("OPENBENCH index=\(stats.indexing) media=\(stats.media) pages=\(stats.pages)")
                    } else { result = try original() }
                    let duration = OpenTiming.now-tick
                    print("OPENBENCH fast=\(fast) seconds=\(duration) bytes=\(NativeDocumentStamp(at:url)?.size ?? 0)")
                    XCTAssertTrue(result == deck)
                }
            }
        }
    }
    func testLegacyAndLargeText() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        let id = UUID()
        var page = Slide()
        page.objects = [SlideObject(kind:.image,imageID:id)]
        var d = Deck(slides:[page],images:[id:Data(repeating:255,count:600000)])
        try JSONEncoder().encode(d).write(to:url)
        XCTAssertTrue(try NativeReader.read(url).deck == d)
        d.slides[0].speakerNotes = String(repeating:"ABCD",count:2000)
        try NativeWriter.write(d,to:url)
        XCTAssertTrue(try SlidesDocument.readNative(url).deck == d)
        var raw = try Data(contentsOf:url)
        raw.removeLast()
        try raw.write(to:url)
        XCTAssertThrowsError(try NativeReader.read(url))
    }
    func testLargeDeckWithoutImages() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        var d = Deck(slides:(0..<1250).map { Slide(speakerNotes:"\($0) \\\"},{} ",objects:[SlideObject()]) })
        try NativeWriter.write(d,to:url)
        let read = try NativeReader.read(url)
        XCTAssertTrue(read.deck == d)
        XCTAssertGreaterThan(read.stats?.batches ?? 0,1)
        d.slides[1200].id = d.slides[0].id
        try NativeWriter.write(d,to:url)
        XCTAssertThrowsError(try NativeReader.read(url))
    }
}
