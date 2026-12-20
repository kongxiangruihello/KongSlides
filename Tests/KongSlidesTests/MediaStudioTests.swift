import XCTest
import AppKit
@testable import KongSlides

final class MediaStudioTests:XCTestCase {
    func testEveryChartRendersAndCanReopen() throws {
        for kind in CourseGraphic.Kind.allCases {
            let g = CourseGraphic(kind:kind,title:kind.rawValue,source:kind.sample)
            let asset = try g.asset()
            XCTAssertNotNil(NSImage(data:asset.png))
            XCTAssertNotNil(asset.pdf)
            let id = UUID()
            var o = SlideObject(kind:.image,width:800,height:450,imageID:id)
            o.graphicData = g; o.vectorPDF = asset.pdf
            let deck = Deck(slides:[Slide(objects:[o])],images:[id:asset.png])
            let restored = try JSONDecoder().decode(Deck.self,from:JSONEncoder().encode(deck)).validated()
            XCTAssertEqual(restored,deck)
            XCTAssertNotNil(ClassroomExport.image(restored.slides[0],images:restored.images,canvas:.widescreen,longEdge:460))
        }
    }
    func testInputAndClipValidation() throws {
        XCTAssertThrowsError(try CourseGraphic(kind:.pie,source:"甲,-1").rows())
        XCTAssertThrowsError(try CourseGraphic(kind:.tree,source:"甲\n乙,丙").rows())
        XCTAssertThrowsError(try CourseGraphic(kind:.line,source:"甲,nan").rows())
        XCTAssertEqual(try CourseGraphic(kind:.timeline,source:"1900,乙\n-551,甲").rows().first?.label,"甲")
        XCTAssertEqual(ClipOptions(start:10,end:25).limit(30),25)
        XCTAssertFalse(ClipOptions(start:8,end:3).valid)
        XCTAssertTrue(ClipOptions(start:8,end:0).valid)
    }
    func testEmbeddedAudioRoundTripAndInventory() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        defer { try? FileManager.default.removeItem(at:file) }
        let id = UUID()
        let track = SlideMovie(format:.wav,bytes:Data(repeating:55,count:2048))
        var object = SlideObject(kind:.image,imageID:id,movie:track)
        object.presetShape = "ellipse"
        let deck = Deck(slides:[Slide(objects:[object]),Slide(objects:[object])],images:[id:try CourseGraphic().asset().png])
        XCTAssertTrue(MediaStudio.audit(deck).contains("重复"))
        try PowerPoint.write(deck,to:file)
        let result = try PowerPoint.read(file,prepareImage:{$0}).deck
        XCTAssertEqual(result.slides[0].objects.first?.movie,track)
        XCTAssertEqual(result.slides[0].objects.first?.presetShape,"ellipse")
    }
}

extension MediaStudioTests {
    func testStaticSVGAndUnsupportedReferences() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".svg")
        defer { try? FileManager.default.removeItem(at:file) }
        let source = #"<svg xmlns="http://www.w3.org/2000/svg" width="240" height="100" viewBox="0 0 240 100"><rect width="240" height="100" fill="navy"/></svg>"#
        try Data(source.utf8).write(to:file)
        let drawing = try StudioAsset.read(file)
        XCTAssertNotNil(drawing.pdf)
        XCTAssertNotNil(NSImage(data:drawing.png))
        try Data("<svg><script/></svg>".utf8).write(to:file)
        XCTAssertThrowsError(try StudioAsset.read(file))
    }
}
