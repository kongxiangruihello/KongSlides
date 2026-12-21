import Foundation
import XCTest
@testable import KongSlides

final class NativeCacheTests:XCTestCase {
    func testSavedIndexColdWarmPreviewAndRecovery() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".kongslides")
        let idx = NativeOpenCache.path(url,"idx"),raw = NativeOpenCache.path(url,"media")
        let fm = FileManager.default
        func clean() {
            NativeOpenCache.queue.sync {}
            for file in [idx,raw] { try? fm.removeItem(at:file) }
        }
        defer { clean();try? fm.removeItem(at:url) }
        var deck = Deck(slides:[])
        var ids = [UUID]()
        for i in 0..<498 {
            let id = UUID(); ids.append(id)
            deck.images[id] = Data(repeating:UInt8(i%251),count:256*1024+i%5)
        }
        for i in 0..<2298 {
            let page = Slide(speakerNotes:"讲稿 \(i)",objects:[SlideObject(text:"主题 \(i)"),SlideObject(kind:.image,imageID:ids[i%ids.count])])
            deck.slides.append(page)
        }
        try NativeWriter.write(deck,to:url)
        NativeOpenCache.queue.sync {}
        let saved = try NativeReader.read(url)
        XCTAssertTrue(saved.deck == deck)
        XCTAssertTrue(saved.stats?.indexHit == true)
        clean()
        let target = deck.slides[1805].id
        var previewed = false
        let start = OpenTiming.now
        let cold = try NativeReader.read(url,preferred:target) { page,images,_,number,total in
            previewed = true
            XCTAssertEqual(number,1806)
            XCTAssertEqual(total,2298)
            XCTAssertEqual(page.id,target)
            XCTAssertEqual(images.count,1)
            XCTAssertTrue(images[ids[1805%498]] == deck.images[ids[1805%498]])
            print("CACHEBENCH previewDataMS=\((OpenTiming.now-start)*1000)")
        }
        let coldTime = OpenTiming.now-start
        XCTAssertTrue(previewed)
        XCTAssertEqual(cold.stats?.indexHit,false)
        XCTAssertTrue(cold.deck == deck)
        NativeOpenCache.queue.sync {}
        let warmStart = OpenTiming.now
        let warm = try NativeReader.read(url)
        let warmTime = OpenTiming.now-warmStart
        let c = try XCTUnwrap(cold.stats),w = try XCTUnwrap(warm.stats)
        XCTAssertTrue(w.indexHit); XCTAssertTrue(w.mediaHit)
        XCTAssertEqual(w.count,498)
        XCTAssertTrue(warm.deck == deck)
        print("CACHEBENCH bytes=\(c.fileBytes) coldMS=\(coldTime*1000) warmMS=\(warmTime*1000) coldIndexMS=\(c.indexing*1000) warmIndexMS=\(w.indexing*1000)")
        let first = try XCTUnwrap(warm.deck.images[ids[1]])
        XCTAssertEqual(first.startIndex,0)
        XCTAssertEqual(first[0],1)
        var detached = first
        detached[0] = 9
        XCTAssertEqual(warm.deck.images[ids[1]]?[0],1)
        try Data("corrupt".utf8).write(to:raw,options:.atomic)
        let repaired = try NativeReader.read(url)
        XCTAssertTrue(repaired.deck == deck)
        XCTAssertEqual(repaired.stats?.mediaHit,false)
        NativeOpenCache.queue.sync {}
        try Data("bad index".utf8).write(to:idx,options:.atomic)
        let fresh = try NativeReader.read(url)
        XCTAssertEqual(fresh.stats?.indexHit,false)
        XCTAssertTrue(fresh.deck == deck)
        NativeOpenCache.queue.sync {}
        clean()
        deck.slides.swapAt(1805,101)
        try NativeWriter.write(deck,to:url)
        clean()
        var restoredNumber = 0
        let reordered = try NativeReader.read(url,preferred:target) { slide,_,_,number,_ in
            if slide.id == target { restoredNumber = number }
        }
        XCTAssertEqual(restoredNumber,102)
        XCTAssertTrue(reordered.deck == deck)
        NativeOpenCache.queue.sync {}
        deck.slides.swapAt(1805,101)
        let copy = url.appendingPathExtension("new")
        defer { try? fm.removeItem(at:copy);try? fm.removeItem(at:NativeOpenCache.path(copy,"idx")) }
        var changed = Deck(slides:Array(deck.slides.reversed()))
        for i in changed.slides.indices { changed.slides[i].objects.removeLast() }
        try NativeWriter.write(changed,to:copy)
        _ = try fm.replaceItemAt(url,withItemAt:copy)
        let replacement = try NativeReader.read(url)
        XCTAssertTrue(replacement.deck == changed)
        XCTAssertEqual(replacement.stats?.indexHit,false)
        XCTAssertTrue(warm.deck == deck)
    }
}
