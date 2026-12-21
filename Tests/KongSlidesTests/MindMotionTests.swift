import AppKit
import XCTest
@testable import KongSlides

final class MindMotionTests:XCTestCase {
    func sample(_ count:Int) -> MindTree {
        var list = [MindNodeData(name:"孔子思想")]
        for i in 1..<count {
            let parent = list[(i-1)/4].id
            list.append(MindNodeData(parent:parent,name:"节点\(i)"))
        }
        return MindTree(nodes:list)
    }
    func testBranch() {
        var tree = sample(40)
        let s = MindScene(tree,title:"")
        let index = MindIndex(s)
        let move = BranchDrag(1,.zero,s,index)
        XCTAssertTrue(move.skipped.contains(5))
        let a = s.nodes[1].id, b = s.nodes[5].id, c = s.nodes[2].id
        XCTAssertFalse(tree.attachBranch(a,to:b))
        let p = CGPoint(x:s.boxes[2].midX,y:s.boxes[2].midY)
        XCTAssertEqual(move.target(p,s),2)
        move.commit(.zero,scene:s,tree:&tree)
        XCTAssertNotNil(tree.nodes[5].point)
        XCTAssertTrue(tree.attachBranch(a,to:c))
        XCTAssertNil(tree.nodes[5].point)
        XCTAssertTrue(tree.valid)
        XCTAssertEqual(tree.nodes[1].parent,c)
    }
    func testSnapAndBounds() {
        var s = MindScene(sample(30),title:"")
        let d = BranchDrag(2,.zero,s,MindIndex(s))
        let p = CGPoint(x:3000,y:-3000)
        let offset = d.shift(p,s,tolerance:5)
        XCTAssertEqual(d.hull.maxX+offset.x,960,accuracy:0.001)
        XCTAssertEqual(d.hull.minY+offset.y,0,accuracy:0.001)
        let first = d.shift(CGPoint(x:4,y:4),s,tolerance:5)
        s.boxes[2] = s.boxes[2].offsetBy(dx:3,dy:3)
        XCTAssertEqual(first,d.shift(CGPoint(x:4,y:4),s,tolerance:5))
    }
    func testInputAndThemes() throws {
        var t = sample(20)
        let name = "修己以敬，修己以安人，修己以安百姓"
        let lines = NodeMetrics.wrap(name,font:.systemFont(ofSize:20),width:86)
        XCTAssertTrue(lines.contains("\n"))
        XCTAssertEqual(lines.replacingOccurrences(of:"\n",with:""),name)
        t.nodes[1].name = name
        t.nodes[1].contentSize = NodeMetrics.size(name,node:t.nodes[1],root:false)
        for theme in MindTheme.allCases {
            t.theme = theme
            let data = try JSONEncoder().encode(t)
            let copy = try JSONDecoder().decode(MindTree.self,from:data)
            XCTAssertEqual(try MindTree(copy.graphic("孔子")),t)
            XCTAssertEqual(MindScene(copy,title:"").tint(0),theme.root)
        }
    }
    func testLayoutAndDragCost() {
        for n in [100,500,1000] {
            let t = sample(n), id = t.nodes.last!.id
            var layout = [Double](), drag = [Double]()
            for k in 0..<20 {
                var tree = t
                let start = ProcessInfo.processInfo.systemUptime
                _ = tree.add(id,mode:0)
                let s = MindScene(tree,title:"")
                let index = MindIndex(s)
                layout.append((ProcessInfo.processInfo.systemUptime-start)*1000)
                XCTAssertEqual(index.ids.count,n+1)
                let d = BranchDrag(1,.zero,s,index)
                let p = CGPoint(x:150+k,y:200)
                let tick = ProcessInfo.processInfo.systemUptime
                let offset = d.shift(p,s,tolerance:4)
                let target = d.target(p,s)
                drag.append((ProcessInfo.processInfo.systemUptime-tick)*1000)
                XCTAssertTrue(offset.x.isFinite)
                if let target { XCTAssertFalse(d.skipped.contains(target)) }
            }
            print("MINDPERF nodes=\(n) addLayoutIndexP95ms=\(layout.sorted()[18]) dragHitSnapP95ms=\(drag.sorted()[18])")
        }
    }
}
