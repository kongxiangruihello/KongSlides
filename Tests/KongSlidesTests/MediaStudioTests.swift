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

extension MediaStudioTests {
    func testMindMapBranches() throws {
        let graph = CourseGraphic(kind:.mindMap,title:"孔子",source:"孔子\n礼，孔子\n仁，孔子\n爱人，仁\n克己，礼")
        let rows = try graph.rows()
        let nodes = CourseGraphic.mindLayout(rows)
        XCTAssertEqual(nodes.count,5)
        XCTAssertLessThan(nodes[2].box.midX,nodes[0].box.midX)
        XCTAssertGreaterThan(nodes[1].box.midX,nodes[0].box.midX)
        XCTAssertEqual(nodes[3].branch,nodes[2].branch)
        XCTAssertEqual(nodes[4].branch,nodes[1].branch)
        for source in ["根\n子,不存在","根\n甲,乙\n乙,甲","根\n子,子","根,上级"] {
            XCTAssertThrowsError(try CourseGraphic(kind:.mindMap,source:source).rows())
        }
    }

    func testMindMapBounds() throws {
        for source in [CourseGraphic.Kind.mindMap.sample,
                       (["0"]+(1...11).map { "\($0),0" }).joined(separator:"\n"),
                       (["0"]+(1...11).map { "\($0),\($0-1)" }).joined(separator:"\n")] {
            let rows = try CourseGraphic(kind:.mindMap,source:source).rows()
            let boxes = CourseGraphic.mindLayout(rows).map(\.box)
            for (i,box) in boxes.enumerated() {
                XCTAssertTrue(CGRect(x:0,y:0,width:960,height:458).contains(box))
                for prior in boxes.prefix(i) { XCTAssertFalse(box.intersects(prior)) }
            }
        }
    }

    func testDirectGraphicUpdatePreservesIdentityAndCopy() throws {
        let page = Slide()
        let original = CourseGraphic()
        var (deck,id) = try Deck(slides:[page]).applyingGraphic(original,to:GraphicRequest(page:page.id))
        deck.slides[0].objects[0].buildEffect = LectureEffect()
        deck.slides[0].objects[0].x = 42
        deck.slides[0].objects[0].width = 400
        var copy = deck.slides[0].objects[0]
        copy.id = UUID()
        deck.slides[0].objects.append(copy)
        let edit = GraphicRequest(page:page.id,target:id,original:original)
        let graph = CourseGraphic(kind:.mindMap,title:"孔子思想",source:CourseGraphic.Kind.mindMap.sample)
        let live = try XCTUnwrap(GraphicCanvasDraft(page:deck.slides[0],images:deck.images,request:edit,asset:try graph.asset()))
        XCTAssertNotEqual(live.slide.objects[0].imageID,copy.imageID)
        XCTAssertEqual(live.slide.objects[1],copy)
        XCTAssertEqual(live.slide.objects[0].frame,copy.frame)
        XCTAssertEqual(deck.slides[0].objects[0].graphicData,original)
        XCTAssertEqual(deck.images.count,1)
        let (next,changed) = try deck.applyingGraphic(graph,to:edit)
        XCTAssertEqual(id,changed)
        XCTAssertEqual(next.slides[0].objects.count,2)
        let updated = next.slides[0].objects[0]
        XCTAssertEqual(updated.frame,copy.frame)
        XCTAssertEqual(updated.buildEffect,copy.buildEffect)
        XCTAssertEqual(updated.graphicData,graph)
        XCTAssertEqual(next.slides[0].objects[1],copy)
        XCTAssertNotEqual(updated.imageID,copy.imageID)
        XCTAssertEqual(next.images.count,2)
        XCTAssertThrowsError(try next.applyingGraphic(original,to:edit))
        deck.slides[0].objects[0].locked = true
        XCTAssertThrowsError(try deck.applyingGraphic(graph,to:edit))
        XCTAssertFalse(SlideObject(kind:.image).canEditGraphic)
    }
}

extension MediaStudioTests {
    func testMindMapFlexibleInput() throws {
        let source = CourseGraphic.Kind.mindMap.sample + "\n因材施教2,教育，\n因材施教,教育，  \n论语，经典\n经典\n子路,因材施教"
        let g = CourseGraphic(kind:.mindMap,title:String(repeating:"学",count:40),source:source)
        let rows = try g.rows()
        XCTAssertEqual(rows.count,16)
        XCTAssertEqual(rows[11].parent,4)
        XCTAssertEqual(rows[12].parent,4)
        XCTAssertEqual(rows[13].parent,14)
        XCTAssertEqual(rows[14].parent,0)
        XCTAssertEqual(rows[15].parent,12)
        XCTAssertEqual(rows[13].level,2)
        let layout = CourseGraphic.mindLayout(rows)
        XCTAssertEqual(layout[13].branch,layout[14].branch)
        XCTAssertNotNil(try g.asset().pdf)
        let restored = try JSONDecoder().decode(CourseGraphic.self,from:JSONEncoder().encode(g))
        XCTAssertEqual(restored,g)
    }

    func testMindMapLargeAndDeep() throws {
        let deep = (["0"] + (1...5000).map { "\($0),\($0-1)" }).joined(separator:"\n")
        let rows = try CourseGraphic(kind:.mindMap,source:deep).rows()
        XCTAssertEqual(rows.last?.level,5000)
        let nodes = CourseGraphic.mindLayout(rows)
        XCTAssertEqual(nodes.count,5001)
        XCTAssertTrue(nodes.allSatisfy { $0.box.width > 0 && $0.box.maxX <= 960 })
        let source = (["中心"] + (1...128).map { "分支\($0)，中心，" } + [String(repeating:"学",count:32)]).joined(separator:"\r\n")
        let g = CourseGraphic(kind:.mindMap,source:source)
        XCTAssertEqual(try g.rows().count,130)
        XCTAssertNotNil(NSImage(data:try g.asset().png))
    }
}

extension MediaStudioTests {
    func testDirectTargetsInAllGraphics() throws {
        for kind in CourseGraphic.Kind.allCases {
            let g = CourseGraphic(kind:kind,title:"示例",source:kind.sample)
            var hits = [ChartHit]()
            _ = try g.asset(hit:{hits.append($0)})
            let rows = try g.rows()
            XCTAssertEqual(Set(hits.map(\.row)),Set(-1..<rows.count))
            for h in hits {
                XCTAssertTrue(h.contains(CGPoint(x:h.box.midX,y:h.box.midY)),kind.rawValue)
            }
            if kind == .tree { XCTAssertThrowsError(try g.changing(0,.rename("导论"))) }
            let renamed = try g.changing(0,.rename("课程总论"))
            XCTAssertEqual(try renamed.rows().first?.label,"课程总论")
            XCTAssertEqual(try renamed.rows().map(\.parent),rows.map(\.parent))
            XCTAssertEqual(try g.changing(-1,.rename("课程")).title,"课程")
            if [.line,.bar,.pie,.timeline].contains(kind) {
                XCTAssertTrue(hits.contains { $0.number })
                XCTAssertTrue(try g.changing(0,.number("1937")).rows().contains { $0.value == 1937 })
            }
        }
    }
    func testDirectMindMapRelationships() throws {
        let g = CourseGraphic(kind:.mindMap,source:"中心\n甲,中心\n乙,中心\n丙,甲")
        let moved = try g.changing(1,.attach(2))
        XCTAssertEqual(try moved.rows().map(\.level),[0,2,1,3])
        XCTAssertThrowsError(try moved.changing(2,.attach(3)))
        XCTAssertEqual(try moved.changing(1,.remove).rows().last?.parent,2-1)
        XCTAssertEqual(try moved.changing(3,.add(child:true)).rows().last?.parent,3)
        XCTAssertEqual(try moved.changing(3,.add(child:false)).rows().last?.parent,1)
        XCTAssertThrowsError(try g.changing(0,.remove))
        let duplicate = CourseGraphic(kind:.mindMap,source:"中心\n甲,中心\n乙,中心\n丙,甲")
        XCTAssertThrowsError(try duplicate.changing(2,.rename("甲")))
    }
    func testDirectUndoSaveExport() throws {
        let g = CourseGraphic(kind:.line,source:"甲,5\n乙,9")
        let model = ChartSession(g)
        model.select(ChartHit(0,.zero,number:true))
        model.input = "-1.25"
        XCTAssertTrue(model.finish())
        let after = model.draft
        XCTAssertEqual(try after.rows().first?.value,-1.25)
        model.undo()
        XCTAssertEqual(model.draft,g)
        model.redo()
        XCTAssertEqual(model.draft,after)
        let page = Slide()
        let (initial,id) = try Deck(slides:[page]).applyingGraphic(g,to:GraphicRequest(page:page.id))
        let (edited,_) = try initial.applyingGraphic(model.draft,to:GraphicRequest(page:page.id,target:id,original:g))
        let restored = try JSONDecoder().decode(Deck.self,from:JSONEncoder().encode(edited)).validated()
        let item = restored.slides[0].objects[0]
        XCTAssertEqual(item.graphicData,after)
        let coordinates = ChartCoordinates(item)
        let p = CGPoint(x:321,y:170)
        let q = coordinates.source(coordinates.local(p))
        XCTAssertEqual(q.x,p.x,accuracy:0.001)
        XCTAssertEqual(q.y,p.y,accuracy:0.001)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pptx")
        defer { try? FileManager.default.removeItem(at:file) }
        try PowerPoint.write(restored,to:file)
        let imported = try PowerPoint.read(file,prepareImage:{$0}).deck
        XCTAssertFalse(imported.images.isEmpty)
    }
}
