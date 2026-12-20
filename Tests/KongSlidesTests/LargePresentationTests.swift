import Foundation
import XCTest
@testable import KongSlides

final class LargePresentationTests: XCTestCase {
    func testImportBeyondFormerSlideLimit() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        let slides = (1...2300).map { Slide.titleSlide("第 \($0) 页", subtitle: "课堂") }
        try PowerPoint.write(Deck(slides: slides), to: url)
        var previewPages: [Int] = []
        let cover = try PowerPoint.read(url, progress: { page, _ in previewPages.append(page) },
                                        coverOnly: true, prepareImage: { $0 })
        XCTAssertEqual(cover.totalPages, 2300)
        XCTAssertEqual(cover.deck.slides.count, 1)
        XCTAssertEqual(previewPages, [0, 1])
        var checks: [String: Int] = [:]
        let start = ProcessInfo.processInfo.systemUptime
        let deck = try PowerPoint.read(url, fontAvailable: { name in
            checks[name, default: 0] += 1
            return false
        }, prepareImage: { $0 }).deck
        print("2300-page PPTX import seconds", ProcessInfo.processInfo.systemUptime - start)
        let serialStart = OpenTiming.now
        let baseline = try PowerPoint.readForEditor(url,preferredIndex:2111).deck
        print("2300-page editor serial seconds",OpenTiming.now-serialStart)
        XCTAssertEqual(baseline.slides.count,2300)
        let parallelStart = OpenTiming.now
        var first: Slide?
        var previewSeconds = 0.0
        var events = [Int]()
        let grouped = try PowerPoint.readForEditor(url,preferredIndex:2111,firstPage:{ slide,_,_ in
            first = slide
            previewSeconds = OpenTiming.now - parallelStart
        },parallelOpen:ImportStop(),progress:{ n,_ in events.append(n) }).deck
        print("2300-page parallel seconds",OpenTiming.now-parallelStart,"priority",previewSeconds)
        XCTAssertEqual(first?.id,grouped.slides[2111].id)
        XCTAssertEqual(events,Array(0...2300))
        XCTAssertEqual(grouped.slides.map(\.title),deck.slides.map(\.title))
        XCTAssertEqual(grouped.slides.map { $0.importReport?.sourcePage },deck.slides.map { $0.importReport?.sourcePage })
        let stop = ImportStop()
        stop.cancel()
        XCTAssertThrowsError(try PowerPoint.readForEditor(url,parallelOpen:stop))
        XCTAssertFalse(checks.isEmpty)
        XCTAssertTrue(checks.values.allSatisfy { $0 == 1 })
        XCTAssertEqual(deck.slides.map { $0.importReport?.sourcePage }, (1...2300).map { Optional($0) })
        XCTAssertEqual(cover.deck.slides.first?.title, deck.slides.first?.title)
        XCTAssertEqual(deck.slides.count, 2300)
        XCTAssertEqual(deck.slides.last?.importReport?.sourcePage, 2300)
        XCTAssertTrue(deck.slides.last?.objects.contains { $0.text == "第 2300 页" } == true)
    }

    func testThemeFontsFollowLanguageAndLayoutChanges() throws {
        var context = PowerPointLayout()
        context.theme = try XMLElement(xmlString: """
        <theme><themeElements><fontScheme>
          <majorFont><latin typeface="Title"/></majorFont>
          <minorFont><ea typeface="Fallback"/><font script="Hans" typeface="SC"/>
          <font script="Hant" typeface="TC"/></minorFont>
        </fontScheme></themeElements></theme>
        """)
        let title = try XMLElement(xmlString: "<rPr><latin typeface='+mj-lt'/></rPr>")
        let simplified = try XMLElement(xmlString: "<rPr lang='zh-CN'><ea typeface='+mn-ea'/></rPr>")
        let traditional = try XMLElement(xmlString: "<rPr lang='zh-TW'><ea typeface='+mn-ea'/></rPr>")
        XCTAssertEqual(context.font([title], text: "Title"), "Title")
        XCTAssertEqual(context.font([simplified], text: "课件"), "SC")
        XCTAssertEqual(context.font([traditional], text: "課件"), "TC")
        context.theme = nil
        XCTAssertNil(context.font([simplified], text: "课件"))
    }

    func testImportLimits() {
        XCTAssertEqual(PowerPoint.maxImportedSlides, 5_000)
        XCTAssertEqual(PowerPoint.maxNonVideoReadBytes, 1_610_612_736)
    }
}
