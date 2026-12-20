import XCTest
@testable import KongSlides

final class LectureMotionTests:XCTestCase {
    func testParagraphAndReverse() throws {
        var slide = Slide.titleSlide("甲\n乙",subtitle:"注")
        slide.objects[0].buildEffect = LectureEffect(kind:.paragraph)
        slide.objects[1].buildEffect = LectureEffect(kind:.vanish,trigger:.after,order:1,delay:1)
        let plan = LecturePlan(slide)
        XCTAssertEqual(plan.count,2)
        let decoration = try XCTUnwrap(slide.objects.first(where: { $0.kind == .rectangle }))
        for step in [0,1,2,1,0] {
            XCTAssertTrue(plan.frame(slide,step:step,elapsed:3).0.objects.contains(decoration))
        }
        XCTAssertEqual(plan.frame(slide,step:0,elapsed:10).0.objects.filter { $0.kind == .text }.map(\.text),["注"])
        XCTAssertEqual(plan.frame(slide,step:2,elapsed:2).0.objects.filter { $0.kind == .text }.map(\.text),["甲\n乙"])
        XCTAssertEqual(plan.frame(slide,step:1,elapsed:3).0.objects.filter { $0.kind == .text }.map(\.text),["甲","注"])
    }
    func testTogether() {
        var slide = Slide.titleSlide("甲",subtitle:"注")
        slide.objects[0].buildEffect = LectureEffect(duration:1)
        slide.objects[1].buildEffect = LectureEffect(kind:.fadeOut,trigger:.together,order:1,duration:1)
        let plan = LecturePlan(slide)
        XCTAssertEqual(plan.count,1)
        XCTAssertEqual(plan.frame(slide,step:1,elapsed:0.5).1.values.sorted(),[0.5,0.5])
    }
    func testPPTX() throws {
        var slide = Slide.titleSlide("甲",subtitle:"乙")
        slide.cut = .wipe
        slide.objects[0].buildEffect = LectureEffect(kind:.appear)
        slide.objects[1].buildEffect = LectureEffect(kind:.vanish,order:1)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pptx")
        defer { try? FileManager.default.removeItem(at:file) }
        try PowerPoint.write(Deck(slides:[slide]),to:file)
        let deck = try PowerPoint.read(file,prepareImage:{$0}).deck
        XCTAssertEqual(deck.slides.first?.cut,.wipe)
        XCTAssertEqual(deck.slides.first?.objects.compactMap{$0.buildEffect?.kind},[.appear,.vanish])
    }
}
