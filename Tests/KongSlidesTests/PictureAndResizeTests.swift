import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import KongSlides

final class PictureAndResizeTests:XCTestCase {
    func testDragBothWaysAndClamp() {
        let area = CGSize(width:700,height:450)
        let initial = MindResize.input(center:CGPoint(x:690,y:440),preferred:CGSize(width:220,height:85),limit:area)
        XCTAssertEqual(initial.maxX,700)
        XCTAssertEqual(initial.maxY,450)
        let bigger = MindResize.drag(initial,by:CGSize(width:-130,height:-70),limit:area,fromTop:true)
        XCTAssertEqual(bigger,CGSize(width:350,height:155))
        let small = MindResize.drag(initial,by:CGSize(width:-800,height:-700),limit:area)
        XCTAssertEqual(small,CGSize(width:150,height:58))
        let start = MindResize.input(center:.zero,preferred:small,limit:area)
        XCTAssertEqual(MindResize.drag(start,by:area,limit:area),area)
    }
    func testNodeSizeAndLegacy() throws {
        let old = MindTree(nodes:[MindNodeData(name:"中心")])
        var tree = try JSONDecoder().decode(MindTree.self,from:JSONEncoder().encode(old))
        XCTAssertNil(tree.nodes[0].customSize)
        let custom = CGSize(width:320,height:120)
        tree.nodes[0].customSize = custom
        tree.nodes[0].point = CGPoint(x:950,y:530)
        let g = try JSONDecoder().decode(CourseGraphic.self,from:JSONEncoder().encode(tree.graphic("主题")))
        let scene = MindScene(try MindTree(g),title:g.title)
        XCTAssertEqual(scene.boxes[0].size,custom)
        XCTAssertTrue(CGRect(x:0,y:0,width:960,height:540).contains(scene.boxes[0]))
        XCTAssertNotNil(try g.asset().pdf)
        tree.nodes[0].customSize = .zero
        XCTAssertFalse(tree.valid)
    }
    func testSavePictureAppearanceAndOriginal() throws {
        let asset = try StudioAsset.make(size:CGSize(width:80,height:40)) { cg,rect in
            cg.setFillColor(gray:0.3,alpha:1); cg.fill(rect)
        }
        let id = UUID()
        var item = SlideObject(kind:.image,width:80,height:40,imageID:id)
        item.pictureAppearance = PictureAppearance(angle:90,opacity:0.5)
        let original = try PictureExport.encode(item,data:asset.png,format:.original)
        XCTAssertEqual(original,asset.png)
        XCTAssertEqual(try PictureExport.type(.original,original),.png)
        let png = try PictureExport.encode(item,data:original,format:.png)
        let decoded = try XCTUnwrap(SlideDrawing.picture(png))
        XCTAssertEqual(decoded.width,160)
        XCTAssertEqual(decoded.height,320)
        let pixels = try XCTUnwrap(CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        pixels.draw(decoded,in:CGRect(x:0,y:0,width:1,height:1))
        let alpha = try XCTUnwrap(pixels.data).assumingMemoryBound(to:UInt8.self)[3]
        XCTAssertTrue((120...135).contains(Int(alpha)))
        let jpg = try PictureExport.encode(item,data:original,format:.jpeg)
        XCTAssertEqual(try PictureExport.type(.original,jpg),.jpeg)
        XCTAssertFalse(PictureExport.filename("课件/插图.png",page:2,type:.jpeg).contains("/"))
        XCTAssertThrowsError(try PictureExport.encode(item,data:Data(),format:.png))
    }
}
