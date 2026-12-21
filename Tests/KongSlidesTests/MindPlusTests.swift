import XCTest
import SwiftUI
import AppKit
@testable import KongSlides

final class MindPlusTests:XCTestCase {
    @MainActor func testRepeatMouseClicksOnParentWhileChildIsEditing() throws {
        _ = NSApplication.shared
        let page = Slide()
        let board = MindBoard(request:GraphicRequest(page:page.id),page:page,images:[:],canvas:.widescreen,cancel:{},apply:{ _ in })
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
        func event(_ type:NSEvent.EventType,_ r:CGRect,_ count:Int = 1) throws -> NSEvent {
            let rect = canvas.docRect(r)
            let point = canvas.convert(CGPoint(x:rect.midX,y:rect.midY),to:nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:count,pressure:1))
        }
        for n in 1...4 {
            let current = try XCTUnwrap(canvas.owner)
            let box = try XCTUnwrap(current.scene.boxes.first)
            if n != 2 { canvas.mouseMoved(with:try event(.mouseMoved,box)) }
            let button = MindCanvasView.plusFrame(box)
            let down = try event(.leftMouseDown,button,n == 2 ? 2 : 1)
            if n == 2 {
                let point = canvas.pointInMap(down.locationInWindow)
                XCTAssertNotNil(canvas.wireAt(point),"Fixture must reproduce the overlapping connector")
            }
            canvas.mouseDown(with:down)
            canvas.mouseUp(with:try event(.leftMouseUp,button))
            settle()
            let state = try XCTUnwrap(canvas.owner)
            XCTAssertEqual(state.tree.nodes.count,n+1)
            XCTAssertEqual(state.tree.nodes.filter { $0.parent == root }.count,n)
            XCTAssertNil(state.wireID)
            XCTAssertTrue(state.editing)
            XCTAssertEqual(state.node.parent,root)
            state.input = "分支\(n)"
        }
        let final = try XCTUnwrap(canvas.owner)
        final.finish()
        XCTAssertEqual(final.tree.nodes.dropFirst().map(\.name),["分支1","分支2","分支3","分支4"])
        XCTAssertTrue(final.tree.valid)
    }
}
