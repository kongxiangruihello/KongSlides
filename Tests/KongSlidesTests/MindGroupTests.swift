import XCTest
import SwiftUI
import AppKit
@testable import KongSlides

final class MindGroupTests:XCTestCase {
    @MainActor func testMarqueeToggleMoveAndStyle() throws {
        _ = NSApplication.shared
        let page = Slide()
        let center = MindNodeData(name:"中心")
        let children = (1...4).map { MindNodeData(parent:center.id,name:String($0)) }
        let map = MindTree(nodes:[center]+children)
        let board = MindBoard(request:GraphicRequest(page:page.id,original:map.graphic("")),page:page,images:[:],canvas:.widescreen,cancel:{},apply:{ _ in })
        let frame = CGRect(x:0,y:0,width:1280,height:800)
        let window = NSWindow(contentRect:frame,styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView:board)
        host.frame = frame; window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until:Date(timeIntervalSinceNow:0.1))
            host.layoutSubtreeIfNeeded()
        }
        func findCanvas(_ view:NSView) -> MindCanvasView? {
            if let canvas = view as? MindCanvasView { return canvas }
            for child in view.subviews { if let result = findCanvas(child) { return result } }
            return nil
        }
        settle()
        let canvas = try XCTUnwrap(findCanvas(host))
        let root = try XCTUnwrap(canvas.owner?.tree.nodes.first?.id)
        func event(_ type:NSEvent.EventType,_ r:CGRect,_ flags:NSEvent.ModifierFlags = []) throws -> NSEvent {
            let rect = canvas.docRect(r)
            let point = canvas.convert(CGPoint(x:rect.midX,y:rect.midY),to:nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with:type,location:point,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1))
        }
        let state = try XCTUnwrap(canvas.owner)
        let boxes = state.scene.boxes
        let first = children[0].id, third = children[2].id
        let lower = CGRect(x:600,y:30,width:1,height:1)
        let upper = CGRect(x:930,y:510,width:1,height:1)
        canvas.mouseDown(with:try event(.leftMouseDown,lower))
        canvas.mouseDragged(with:try event(.leftMouseDragged,upper))
        canvas.mouseUp(with:try event(.leftMouseUp,upper))
        settle()
        XCTAssertEqual(state.multi,Set([first,third]))
        XCTAssertFalse(state.multi.contains(root))
        for flag in [NSEvent.ModifierFlags.shift,.command] {
            canvas.mouseDown(with:try event(.leftMouseDown,boxes[2],flag))
            canvas.mouseUp(with:try event(.leftMouseUp,boxes[2],flag))
            settle()
            XCTAssertEqual(state.multi.count,flag == .shift ? 3 : 2)
        }
        canvas.mouseDown(with:try event(.leftMouseDown,boxes[1]))
        let next = boxes[1].offsetBy(dx:14,dy:17)
        canvas.mouseDragged(with:try event(.leftMouseDragged,next))
        canvas.mouseUp(with:try event(.leftMouseUp,next))
        settle()
        XCTAssertEqual(state.multi.count,2)
        for j in [1,3] {
            XCTAssertNotNil(state.tree.nodes[j].point)
            XCTAssertEqual(state.tree.nodes[j].parent,root)
        }
        XCTAssertNil(state.tree.nodes[2].point)
        state.groupWire { $0.kind = "弧线" }
        XCTAssertEqual(state.tree.format(first)?.kind,"弧线")
        XCTAssertEqual(state.tree.format(third)?.kind,"弧线")
        XCTAssertNotEqual(state.tree.format(children[1].id)?.kind,"弧线")
        state.restore(true)
        XCTAssertNotEqual(state.tree.format(first)?.kind,"弧线")
        state.selectChildren()
        XCTAssertEqual(state.multi.count,4)
        state.deleteGroup()
        XCTAssertEqual(state.tree.nodes.count,1)
        state.restore(true)
        XCTAssertEqual(state.tree.nodes.count,5)
    }
    func testStylesSaveAndDraw() throws {
        let root = MindNodeData(name:"中心")
        let n = MindNodeData(parent:root.id,name:"分支")
        var tree = MindTree(nodes:[root,n])
        for (i,kind) in WireFormat.kinds.enumerated() {
            let f = WireFormat(kind:kind,dash:WireFormat.patterns[i%6],start:"方块",end:"菱形")
            tree.setWire(n.id,f)
            let saved = try JSONDecoder().decode(MindTree.self,from:JSONEncoder().encode(tree))
            XCTAssertEqual(saved.format(n.id),f)
            let wire = try XCTUnwrap(MindScene(saved,title:"").routedWires().first)
            XCTAssertFalse(wire.ornaments.isEmpty)
            XCTAssertEqual(wire.pattern.isEmpty,f.dash == "实线")
            XCTAssertFalse(try saved.asset(title:"").png.isEmpty)
            if kind == "斜折线" { XCTAssertNotNil(wire.controls["m"]) }
        }
    }
    func testDragVisitsDescendantsOnce() {
        let r = MindNodeData(name:"根")
        let a = MindNodeData(parent:r.id,name:"父")
        let b = MindNodeData(parent:a.id,name:"子")
        let s = MindScene(MindTree(nodes:[r,a,b]),title:"")
        let drag = BranchDrag(2,.zero,s,MindIndex(s),also:[a.id,b.id])
        XCTAssertEqual(drag.moving,[1,2])
    }
}
