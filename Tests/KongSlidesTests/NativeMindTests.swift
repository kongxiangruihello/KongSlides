import XCTest
import AppKit
@testable import KongSlides

final class NativeMindTests:XCTestCase {
    private var legacy: CourseGraphic { CourseGraphic(kind:.mindMap,title:"《论语》",source:"孔子\n甲,孔子\n乙,孔子\n仁,甲\n仁,乙") }
    func testIdentityAndBranchMutations() throws {
        var map = try MindTree(legacy)
        let ids = map.nodes.map(\.id)
        XCTAssertFalse(map.move(ids[1],to:ids[3]))
        XCTAssertTrue(map.move(ids[3],to:ids[2]))
        XCTAssertEqual(map.nodes[4].parent,ids[2])
        let sibling = try XCTUnwrap(map.add(ids[4],mode:1))
        XCTAssertEqual(map.nodes.last?.parent,ids[2])
        let parent = try XCTUnwrap(map.add(sibling,mode:2))
        XCTAssertEqual(map.branch(parent).count,2)
        map.remove(parent)
        XCTAssertEqual(map.branch(ids[2]).count,4)
        var copy = map.branch(ids[2])
        copy[0].parent = nil
        let new = try XCTUnwrap(map.paste(copy,under:ids[1]))
        XCTAssertEqual(map.branch(new).count,4)
        XCTAssertTrue(map.valid)
        XCTAssertEqual(Set(map.nodes.map(\.id)).count,map.nodes.count)
        XCTAssertNotNil(map.add(ids[0],mode:2))
        XCTAssertTrue(map.valid)
        XCTAssertNil(map.nodes[0].parent)
    }
    func testGuidedLectureDoesNotModifyTree() throws {
        var tree = try MindTree(legacy)
        tree.guided = true
        let g = tree.graphic("主题")
        var show = try XCTUnwrap(LessonMind(g))
        XCTAssertEqual(show.scene.nodes.count,1)
        show.choose(tree.nodes[0].id)
        XCTAssertEqual(show.scene.nodes.count,3)
        show.choose(tree.nodes[1].id)
        XCTAssertEqual(show.scene.nodes.count,4)
        show.zoom()
        XCTAssertEqual(show.scene.nodes.count,2)
        show.reset(false)
        XCTAssertEqual(show.scene.nodes.count,5)
        XCTAssertEqual(try MindTree(g),tree)
        XCTAssertFalse(tree.nodes[0].folded)
    }
    func testLayoutsAndExport() throws {
        var tree = try MindTree(legacy)
        tree.nodes[2].note = "讲解备注"
        tree.nodes[3].name = "仁，爱人\n忠恕"
        tree.nodes[3].bold = true
        tree.nodes[1].symbol = "★"
        for layout in MindTree.Layout.allCases {
            tree.layout = layout
            let scene = MindScene(tree,title:"导图")
            XCTAssertEqual(scene.boxes.count,5)
            for (i,box) in scene.boxes.enumerated() {
                XCTAssertTrue(CGRect(x:0,y:0,width:960,height:540).contains(box))
                for other in scene.boxes.prefix(i) { XCTAssertFalse(box.intersects(other),layout.rawValue) }
            }
            let asset = try tree.graphic("导图").asset()
            XCTAssertNotNil(NSImage(data:asset.png))
            XCTAssertNotNil(asset.pdf)
        }
        tree.nodes[2].point = CGPoint(x:210,y:88)
        let page = Slide()
        let (deck,id) = try Deck(slides:[page]).applyingGraphic(legacy,to:GraphicRequest(page:page.id))
        let (edited,chosen) = try deck.applyingGraphic(tree.graphic("导图"),to:GraphicRequest(page:page.id,target:id,original:legacy))
        XCTAssertEqual(id,chosen)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pptx = url.appendingPathExtension("pptx")
        defer { try? FileManager.default.removeItem(at:url); try? FileManager.default.removeItem(at:pptx) }
        try NativeWriter.write(edited,to:url)
        let saved = try SlidesDocument.readNative(url).deck
        let g = try XCTUnwrap(saved.slides[0].objects[0].graphicData)
        XCTAssertEqual(try MindTree(g),tree)
        try PowerPoint.write(saved,to:pptx)
        XCTAssertFalse(try PowerPoint.read(pptx,prepareImage:{$0}).deck.images.isEmpty)
    }
}
