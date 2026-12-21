import AppKit
import XCTest
@testable import KongSlides

final class MindWireTests:XCTestCase {
    func sample() -> MindTree {
        let root = MindNodeData(name:"孔子")
        let ren = MindNodeData(parent:root.id,name:"仁")
        let xiao = MindNodeData(parent:root.id,name:"孝")
        let study = MindNodeData(parent:ren.id,name:"学")
        var t = MindTree(nodes:[root,ren,xiao,study])
        var link = MindRelation(from:xiao.id,to:study.id)
        link.format.label = "为仁之本"
        t.relations = [link]
        return t
    }
    func testRoundTripAndLesson() throws {
        var t = sample()
        let r = try XCTUnwrap(t.relations?.first)
        t.usePreset(.logic)
        let data = try JSONEncoder().encode(t)
        let copy = try JSONDecoder().decode(MindTree.self,from:data)
        XCTAssertTrue(copy.valid)
        XCTAssertEqual(try MindTree(copy.graphic("论语")),t)
        var lesson = try XCTUnwrap(LessonMind(t.graphic("")))
        XCTAssertEqual(lesson.scene.wireKeys.count,4)
        lesson.choose(t.nodes[1].id)
        XCTAssertEqual(lesson.scene.wireKeys.count,2)
        lesson.reset(false)
        XCTAssertEqual(lesson.scene.relations,[r])
        t.remove(r.from)
        XCTAssertEqual(t.relations,[])
        XCTAssertTrue(t.valid)
    }
    func testInvalidLinks() {
        var tree = sample()
        let id = tree.nodes[0].id
        tree.relations = [MindRelation(from:id,to:id)]
        XCTAssertFalse(tree.valid)
        tree.relations = [MindRelation(from:id,to:UUID())]
        XCTAssertFalse(tree.valid)
        tree.relations = [MindRelation(id:id,from:id,to:tree.nodes[1].id)]
        XCTAssertFalse(tree.valid)
    }
    func testStyleScopes() throws {
        var tree = sample()
        let a = tree.nodes[1].id,b = tree.nodes[2].id,c = tree.nodes[3].id
        var f = WireFormat(kind:"折线",width:5,label:"原文")
        tree.setWire(a,f,scope:"当前分支")
        XCTAssertEqual(tree.format(c)?.width,5)
        XCTAssertEqual(tree.format(c)?.label,"")
        XCTAssertNil(tree.format(b)?.width)
        f.width = 8
        tree.setWire(a,f,scope:"同级")
        XCTAssertEqual(tree.format(b)?.width,8)
        XCTAssertEqual(tree.format(c)?.width,5)
        f.end = "箭头"; f.dash = "点线"
        tree.setWire(a,f,scope:"全部")
        XCTAssertEqual(tree.relations?.first?.format.end,"箭头")
        XCTAssertEqual(tree.relations?.first?.format.label,"为仁之本")
        XCTAssertEqual(tree.format(c)?.dash,"点线")
    }
    func testPathAndHandles() throws {
        var t = sample()
        let key = t.nodes[1].id
        var s = MindScene(t,title:"")
        let k = try XCTUnwrap(s.wireKeys.first)
        let art = WireArt(s,k)
        let p = try XCTUnwrap(art.controls["c"])
        let x = CGPoint(x:p.x+10,y:p.y+17)
        let f = art.moved("c",to:x,scene:s)
        t.setWire(key,f)
        s = MindScene(t,title:"")
        let changed = WireArt(s,k)
        XCTAssertEqual(changed.controls["c"],x)
        s.boxes[1] = s.boxes[1].offsetBy(dx:20,dy:7)
        let shifted = WireArt(s,k)
        XCTAssertEqual(shifted.format.pins["c"],CGPoint(x:10,y:17))
        let port = shifted.moved("t",to:CGPoint(x:s.boxes[1].midX,y:s.boxes[1].maxY+1),scene:s)
        XCTAssertEqual(port.pins["t"],CGPoint(x:0,y:1))
        t.tidyWires()
        XCTAssertEqual(t.format(key)?.manual,false)
    }
    func testAvoidAndHit() throws {
        var s = MindScene(sample(),title:"")
        s.boxes = [CGRect(x:30,y:200,width:80,height:50),CGRect(x:600,y:200,width:80,height:50),
                   CGRect(x:310,y:200,width:90,height:50),CGRect(x:200,y:20,width:90,height:50)]
        let k = try XCTUnwrap(s.wireKeys.first)
        let wire = WireArt(s,k,previous:[])
        XCTAssertTrue(wire.detour)
        XCTAssertFalse(wire.hit(CGPoint(x:355,y:225),pad:4))
        XCTAssertTrue(wire.hit(CGPoint(x:110,y:225),pad:4))
        let elbow = WireArt(s,k,override:WireFormat(kind:"圆角折线"))
        let adjusted = elbow.moved("m",to:CGPoint(x:220,y:302),scene:s)
        XCTAssertEqual(WireArt(s,k,override:adjusted).controls["m"]?.x,220)
    }
    func testPresetsAndExport() throws {
        var t = sample()
        for p in WirePreset.allCases {
            t.usePreset(p)
            let s = MindScene(t,title:"")
            let wires = s.routedWires()
            XCTAssertEqual(wires.count,4)
            XCTAssertFalse(wires.last!.caption.isEmpty)
            XCTAssertFalse(try t.asset(title:"").png.isEmpty)
        }
        t.usePreset(.classic)
        XCTAssertEqual(MindScene(t,title:"").routedWires().map(\.weight),[4,4,2.5,1.8])
        for kind in ["直线","曲线","圆角折线","折线","渐细分支","贝塞尔"] {
            t.setWire(t.nodes[1].id,WireFormat(kind:kind,width:12,alpha:0.45,start:"圆点",end:"箭头"))
            XCTAssertFalse(try t.asset(title:"论语").png.isEmpty)
        }
    }
    func testLargeMapRoutes() {
        for count in [100,500,1000] {
            var items = [MindNodeData(name:"中心")]
            for i in 1..<count {
                let p = items[(i-1)/4].id
                items.append(MindNodeData(parent:p,name:"主题\(i)"))
            }
            let scene = MindScene(MindTree(nodes:items),title:"")
            let tick = ProcessInfo.processInfo.systemUptime
            let list = scene.routedWires()
            let ms = (ProcessInfo.processInfo.systemUptime-tick)*1000
            print("WIREPERF nodes=\(count) fullRouteMS=\(ms)")
            XCTAssertEqual(list.count,count-1)
            XCTAssertTrue(list.allSatisfy { !$0.path.isEmpty && $0.points.allSatisfy { $0.x.isFinite && $0.y.isFinite } })
        }
    }
}
