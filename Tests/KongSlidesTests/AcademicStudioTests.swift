import XCTest
import AppKit
@testable import KongSlides

final class AcademicStudioTests: XCTestCase {
    func testMasterResetAndNativeRoundTrip() throws {
        var page = Slide.titleSlide("论语",subtitle:"礼乐")
        var master = AcademicMaster()
        master.capture(page,canvas:.widescreen)
        let original = page.objects[0].x
        page.objects[0].x += 15
        master.apply(&page,canvas:.widescreen,reset:false)
        XCTAssertEqual(page.objects[0].x,original+15)
        master.apply(&page,canvas:.widescreen,reset:true)
        XCTAssertEqual(page.objects[0].x,original,accuracy:0.01)
        XCTAssertEqual(page.objects[0].text,"论语")
        XCTAssertEqual(page.objects[0].textLayout?.westernFont,"Georgia")
        XCTAssertEqual(page.masterKey,master.id)
        var deck = Deck(slides:[page])
        deck.academicMasters = [master,AcademicMaster()]
        let restored = try JSONDecoder().decode(Deck.self,from:JSONEncoder().encode(deck))
        XCTAssertEqual(try restored.validated(),deck)
    }

    func testColumnsAndVertical() throws {
        var o = SlideObject(width:400,height:250,text:"學而時習之，不亦說乎？",fontSize:22)
        for vertical in [true,false] {
            o.typeOptions = AcademicType(columns:vertical ? 1 : 2,vertical:vertical)
            XCTAssertFalse(SlideText.isClipped(o))
            let xml = PowerPoint.textBox(o,id:2)
            XCTAssertTrue(xml.contains(vertical ? "eaVert" : "numCol=\"2\""))
            XCTAssertNotNil(ClassroomExport.image(Slide(objects:[o]),images:[:],canvas:.widescreen,longEdge:400))
        }
        o.typeOptions?.columns = 0
        XCTAssertThrowsError(try Deck(slides:[Slide(objects:[o])]).validated())
    }

    func testShapesAndGuides() {
        let a = SlideObject(kind:.rectangle,x:0,y:0,width:100,height:100)
        var b = a; b.id = UUID(); b.x = 50
        for i in 0...3 {
            let parts = StudioGeometry.combine(a,b,mode:i)
            XCTAssertEqual(parts.reduce(0.0) { $0 + $1.width*$1.height },[15000.0,5000,5000,15000][i])
        }
        let curve = StudioGeometry.curve([.zero,CGPoint(x:10,y:40),CGPoint(x:60,y:10),CGPoint(x:80,y:50)],mode:2,color:"123456")
        XCTAssertEqual(curve.count,32)
        XCTAssertTrue(curve.allSatisfy { $0.connector?.isValid == true })
        var snap = CanvasSnap(delta:CGSize(width:18,height:22))
        snap.applyGrid(a.frame,step:20)
        XCTAssertEqual(snap.delta,CGSize(width:20,height:20))
    }
}

extension AcademicStudioTests {
    func testColumnPPTXImportAndProtectedOriginal() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        defer { try? FileManager.default.removeItem(at:file) }
        var page = Slide.titleSlide("古典文献",subtitle:"提要")
        page.objects[0].typeOptions = AcademicType(columns:2,gap:12)
        page.objects[1].typeOptions = AcademicType(vertical:true)
        try PowerPoint.write(Deck(slides:[page]),to:file)
        let imported = try PowerPoint.read(file,prepareImage: { $0 }).deck
        let objects = imported.slides[0].objects.filter { $0.kind == .text }
        XCTAssertEqual(objects.first?.typeOptions?.columns,2)
        XCTAssertEqual(objects.last?.typeOptions?.vertical,true)
        let before = try Data(contentsOf:file)
        var draft = imported
        draft.academicMasters = [AcademicMaster()]
        let source = SourcePresentation(url:file,stamp:try XCTUnwrap(NativeDocumentStamp(at:file)),original:imported)
        XCTAssertThrowsError(try source.saveOriginal(draft))
        XCTAssertEqual(try Data(contentsOf:file),before)
    }
    func testLockedAndNonTextRemainIntact() throws {
        var page = Slide.titleSlide("文献",subtitle:"导读")
        page.objects[0].locked = true
        let original = page
        var master = AcademicMaster()
        master.capture(page,canvas:.widescreen)
        master.apply(&page,canvas:.widescreen,reset:true)
        XCTAssertEqual(page.objects[0],original.objects[0])
        XCTAssertEqual(page.objects[2].color,original.objects[2].color)
        XCTAssertEqual(page.objects[1].text,original.objects[1].text)
        XCTAssertEqual(master.slots.count,2)
    }
}
