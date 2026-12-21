import XCTest
import SwiftUI
import AppKit
@testable import KongSlides

final class NodeMenuTests:XCTestCase {
    @MainActor func testStyleSubmenusAndUndo() throws {
        _ = NSApplication.shared
        let page = Slide()
        let center = MindNodeData(name:"中心主题")
        let child = MindNodeData(parent:center.id,name:"新主题")
        let tree = MindTree(nodes:[center,child])
        let board = MindBoard(request:GraphicRequest(page:page.id,original:tree.graphic("")),page:page,images:[:],canvas:.widescreen,cancel:{},apply:{ _ in })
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
        let state = try XCTUnwrap(canvas.owner)
        func findButton(_ view:NSView) -> StyleMenuTrigger.Trigger? {
            if let button = view as? StyleMenuTrigger.Trigger { return button }
            for child in view.subviews { if let button = findButton(child) { return button } }
            return nil
        }
        func choose(_ title:String,_ name:String) throws {
            let button = try XCTUnwrap(findButton(canvas))
            XCTAssertGreaterThan(button.bounds.width,20)
            let menu = try XCTUnwrap(button.build?())
            let sub = try XCTUnwrap(menu.item(withTitle:title)?.submenu)
            let item = try XCTUnwrap(sub.item(withTitle:name))
            XCTAssertTrue(item.isEnabled)
            XCTAssertNotNil(item.target)
            sub.performActionForItem(at:sub.index(of:item))
            settle()
        }
        XCTAssertEqual(root,center.id)
        try choose("连接线","斜折线")
        XCTAssertEqual(state.tree.format(child.id)?.kind,"斜折线")
        state.selected = child.id; settle()
        try choose("连接线","S 形曲线")
        try choose("连接线颜色","朱红")
        XCTAssertEqual(state.tree.format(child.id)?.kind,"S 形曲线")
        XCTAssertEqual(state.tree.format(child.id)?.color,"AE4939")
        try choose("字号","32")
        try choose("字体","Songti SC")
        try choose("文字","黑")
        try choose("背景","金")
        try choose("边框","墨蓝")
        try choose("形状","胶囊")
        try choose("图标","★")
        let n = state.node
        XCTAssertEqual(n.size,32)
        XCTAssertEqual(n.font,"Songti SC")
        XCTAssertEqual(n.ink,"000000")
        XCTAssertEqual(n.fill,"D09C32")
        XCTAssertEqual(n.border,"203749")
        XCTAssertEqual(n.shape,"胶囊")
        XCTAssertEqual(n.symbol,"★")
        XCTAssertEqual(state.tree.nodes.first,center)
        XCTAssertEqual(state.nodeMenu(false).item(withTitle:"连接线")?.submenu?.item(withTitle:"S 形曲线")?.state,.on)
        state.restore(true)
        XCTAssertEqual(state.tree.nodes[1].symbol,"")
    }
}
