import SwiftUI
import XCTest
import AppKit
@testable import KongSlides

final class ScholarBarTests:XCTestCase {
    func testEdgesAndZoom() {
        for magnification:CGFloat in [0.5,1,2,4,8] {
            for w:CGFloat in [300,960] {
                let v = CGRect(x:25,y:38,width:w/magnification,height:600/magnification)
                for x in [v.minX,v.midX,v.maxX-10] {
                    for y in [v.minY,v.midY,v.maxY-10] {
                        let r = CGRect(x:x,y:y,width:10,height:10)
                        let rect = ScholarBar.placement(in:v,node:r,zoom:magnification) { _ in false }
                        XCTAssertTrue(v.insetBy(dx:-0.01,dy:-0.01).contains(rect))
                        XCTAssertFalse(rect.intersects(r))
                        XCTAssertEqual(rect.width*magnification,min(w,400),accuracy:0.01)
                    }
                }
            }
        }
    }
    @MainActor func testRenderLightAndDark() throws {
        _ = NSApplication.shared
        for dark in [false,true] {
            let view = ScholarTools(isRoot:false,hasKids:true,folded:dark,edit:{},add:{_ in},fold:{},remove:{}) {
                NSMenu()
            }.environment(\.colorScheme,dark ? .dark : .light)
            let host = NSHostingView(rootView:view)
            host.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            let rect = CGRect(origin:.zero,size:ScholarBar.size)
            let window = NSWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close() }
            host.frame = rect; window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until:Date(timeIntervalSinceNow:0.1))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize,ScholarBar.size)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in:host.bounds))
            host.cacheDisplay(in:host.bounds,to:bitmap)
            // At the 400pt reference size the style control spans x=270...340.
            // Verify the glyphs and chevron leave a clear strip in both appearances.
            func hasInk(_ xs:Range<Int>) -> Bool {
                for x in xs {
                    for y in 21..<41 {
                        guard let pixel = bitmap.colorAt(x:x*bitmap.pixelsWide/400,y:y*bitmap.pixelsHigh/62)?.usingColorSpace(.sRGB) else { continue }
                        if dark ? pixel.greenComponent > 0.58 : pixel.greenComponent < 0.56 { return true }
                    }
                }
                return false
            }
            XCTAssertTrue(hasInk(294..<322))
            XCTAssertFalse(hasInk(324..<327),"Keep the chevron clear of 式")
            XCTAssertTrue(hasInk(328..<339))
            let png = try XCTUnwrap(bitmap.representation(using:.png,properties:[:]))
            XCTAssertGreaterThan(png.count,1000)
            if let folder = ProcessInfo.processInfo.environment["STUDY_PREVIEW_DIR"] {
                let name = dark ? "Study-Toolbar-Dark.png" : "Study-Toolbar-Light.png"
                try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent(name))
            }
        }
    }
}
