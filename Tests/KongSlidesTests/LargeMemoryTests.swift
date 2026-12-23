import Foundation
import XCTest
@testable import KongSlides

final class LargeMemoryTests:XCTestCase {
    private final class Peak:@unchecked Sendable {
        private let lock = NSLock()
        private var top = 0
        func sample() { let bytes = OpenTiming.footprint ?? 0;lock.withLock { top = max(top,bytes) } }
        var bytes:Int { lock.withLock { top } }
    }
    func testCachePressureAndReuse() throws {
        let cache = SlideImageCache()
        let data = try XCTUnwrap(Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGOUt0piYGBgYmBgYGBgAAAIqwC/4jgdqwAAAABJRU5ErkJggg=="))
        let id = UUID()
        let deck = Deck(slides:[Slide(objects:[SlideObject(kind:.image,imageID:id)])],images:[id:data])
        for i in 0..<200 {
            cache.preload(deck,positions:[0,1,-1])
            XCTAssertNotNil(cache.picture(data,id:id,thumbnail:i%2 == 0))
        }
        XCTAssertGreaterThan(cache.rasterBytes,0)
        cache.setPressure(true)
        XCTAssertNotNil(cache.picture(data,id:id,thumbnail:false))
        XCTAssertEqual(cache.rasterBytes,0)
        cache.setPressure(false)
        XCTAssertNotNil(cache.picture(data,id:id,thumbnail:false))
        XCTAssertGreaterThan(cache.rasterBytes,0)
        cache.clear()
        XCTAssertEqual(cache.rasterBytes,0)
    }
    func testRecoveryRollback() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let id = UUID()
        let a = Deck(slides:[Slide(speakerNotes:"上一版")])
        let b = Deck(slides:[Slide(speakerNotes:"新版")])
        for deck in [a,b,b] {
            try RecoveryFiles.write(.init(savedAt:Date(),name:"测试",deck:deck),id:id,in:folder)
        }
        let entry = try XCTUnwrap(RecoveryFiles.entries(in:folder).first)
        XCTAssertEqual(try RecoveryFiles.read(entry),b)
        try Data("damaged".utf8).write(to:entry.url.appendingPathComponent("Parts/current"),options:.atomic)
        XCTAssertThrowsError(try RecoveryFiles.read(entry))
        XCTAssertEqual(try RecoveryFiles.previous(entry),a)
    }
    func testRecoveryRepairsCorruptBlob() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let imageID = UUID()
        let image = Data([1,2,3,4,5,6,7,8])
        let deck = Deck(slides:[Slide(speakerNotes:"完整页面",objects:[SlideObject(kind:.image,imageID:imageID)])],images:[imageID:image])
        let store = DeckStorage(folder:folder)
        let revision = DeckStorage.Revision()
        try store.write(deck,revision:revision)
        let blob = folder.appendingPathComponent(LargeMedia.digest(image))
        // Truncate the blob: incremental write with Revision must detect the size mismatch and rewrite it.
        try Data([0]).write(to:blob,options:.atomic)
        XCTAssertThrowsError(try store.load())
        try store.write(deck,revision:revision)
        XCTAssertEqual(try store.load(),deck)
        // Flip a byte while preserving file size: store() without Revision reuse must also detect and repair it.
        try Data([9,2,3,4,5,6,7,8]).write(to:blob,options:.atomic)
        XCTAssertThrowsError(try store.load())
        try store.write(deck)
        XCTAssertEqual(try store.load(),deck)
    }
    func testBlockBudget() {
        XCTAssertEqual(NativeBlocks.budget(available:200*NativeBlocks.mb),0)
        XCTAssertGreaterThanOrEqual(NativeBlocks.budget(available:12*1024*NativeBlocks.mb),2540*NativeBlocks.mb)
        XCTAssertEqual(NativeBlocks.budget(available:64*1024*NativeBlocks.mb),NativeBlocks.capacity)
    }
    func testRepeatAndRepair() throws { try exercise(full:false) }
    func testLectureScale() throws {
        guard ProcessInfo.processInfo.environment["KONGSLIDES_MEMORY_CHECK"] == "1" else { throw XCTSkip("Run the 3.3 GiB benchmark on demand") }
        try exercise(full:true)
    }
    private func exercise(full:Bool) throws {
        let mb = NativeBlocks.mb
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString+".kongslides")
        let free = try fm.temporaryDirectory.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        if full && free < 10500*mb { throw XCTSkip("Not enough available test storage") }
        let idx = NativeOpenCache.path(url,"idx")
        func cleanup() {
            NativeOpenCache.queue.sync {}
            try? fm.removeItem(at:idx)
            let prefix = idx.deletingPathExtension().lastPathComponent+".block"
            for file in (try? fm.contentsOfDirectory(at:NativeOpenCache.folder,includingPropertiesForKeys:nil)) ?? [] where file.lastPathComponent.hasPrefix(prefix) {
                try? fm.removeItem(at:file)
            }
        }
        defer { cleanup();try? fm.removeItem(at:url) }
        let count = full ? 498 : 40
        var deck = Deck(slides:[])
        let assets = (0..<5).map { Data(repeating:UInt8($0+10),count:full ? 2540*mb/count : 4*mb+5) }
        var ids = [UUID]()
        for i in 0..<count {
            let id = UUID(); ids.append(id)
            deck.images[id] = assets[i%5]
        }
        for i in 0..<2298 {
            deck.slides.append(Slide(speakerNotes:"讲稿 \(i)",objects:[SlideObject(text:"中国近现代思想史 \(i)"),SlideObject(kind:.image,imageID:ids[i%count])]))
        }
        let beforeSave = OpenTiming.footprint ?? 0
        try NativeWriter.write(deck,to:url)
        print("MEMCHECK save full=\(full) before=\(beforeSave/mb) after=\((OpenTiming.footprint ?? 0)/mb)")
        func measure(_ name:String,_ enabled:Bool = true) throws -> NativeReadStats {
            try autoreleasepool {
                let base = OpenTiming.footprint ?? 0
                let peak = Peak()
                let timer = DispatchSource.makeTimerSource(queue:.global(qos:.utility))
                timer.schedule(deadline:.now(),repeating:.milliseconds(15))
                timer.setEventHandler { peak.sample() }
                timer.resume()
                defer { timer.cancel() }
                let start = OpenTiming.now
                let opened = try NativeReader.read(url,useBlocks:enabled)
                let elapsed = (OpenTiming.now-start)*1000
                let live = OpenTiming.footprint ?? 0
                let stats = try XCTUnwrap(opened.stats)
                print("MEMCHECK full=\(full) mode=\(name) size=\(stats.fileBytes/mb) ms=\(Int(elapsed)) footprintBeforeMiB=\(base/mb) liveMiB=\(live/mb) sampledPeak=\(max(peak.bytes,live)/mb) indexMS=\(Int(stats.indexing*1000)) mediaMS=\(Int(stats.media*1000)) hits=\(stats.blockHits)/\(stats.blockCount)")
                XCTAssertEqual(opened.deck.slides.count,2298)
                XCTAssertEqual(opened.deck.images.count,count)
                for (i,id) in ids.enumerated() {
                    let data = try XCTUnwrap(opened.deck.images[id])
                    XCTAssertEqual(data.count,assets[i%5].count)
                    XCTAssertEqual(data.first,UInt8(i%5+10))
                    XCTAssertEqual(data.last,UInt8(i%5+10))
                    if !full { XCTAssertTrue(data == assets[i%5]) }
                }
                return stats
            }
        }
        if full { _ = try measure("legacyIndexed",false) }
        cleanup()
        let cold = try measure("first")
        XCTAssertGreaterThan(cold.blockCount,1)
        XCTAssertEqual(cold.blockHits,0)
        XCTAssertFalse(cold.indexHit)
        let hot = try measure("repeat")
        XCTAssertTrue(hot.indexHit)
        XCTAssertGreaterThan(hot.blockHits,0)
        if !full {
            XCTAssertEqual(hot.blockHits,hot.blockCount)
            try Data([1,2,3]).write(to:NativeOpenCache.path(url,"block0"),options:.atomic)
            let fixed = try measure("repair")
            XCTAssertEqual(fixed.blockHits,cold.blockCount-1)
            for _ in 0..<3 { XCTAssertEqual(try measure("reopen").blockHits,cold.blockCount) }
        }
        print("MEMCHECK full=\(full) afterReleaseMiB=\((OpenTiming.footprint ?? 0)/mb)")
    }
}
