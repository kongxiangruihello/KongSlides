import XCTest
import AppKit
@testable import KongSlides

final class CanvasCropTests:XCTestCase {
    private var item:SlideObject { SlideObject(kind:.image,x:100,y:80,width:400,height:200,imageID:UUID()) }

    func testEdgesCornersAndMovement() throws {
        let model = CanvasCrop(item)
        for grip in CropGrip.allCases where grip != .move {
            let drag = CGSize(width:-40*grip.x,height:-20*grip.y)
            let box = model.drag(model.initial,grip,drag,scale:2)
            XCTAssertEqual(box.width,grip.x == 0 ? 400 : 380)
            XCTAssertEqual(box.height,grip.y == 0 ? 200 : 190)
            let edited = try XCTUnwrap(model.result(box))
            XCTAssertEqual(edited.frame.minX,100+box.minX)
            XCTAssertEqual(edited.frame.minY,80+box.minY)
            XCTAssertEqual(edited.imageID,model.object.imageID)
        }
        let cut = model.drag(model.initial,.nw,CGSize(width:100,height:50),scale:1)
        let moved = model.drag(cut,.move,CGSize(width:-500,height:-400),scale:1)
        XCTAssertEqual(moved,CGRect(x:0,y:0,width:300,height:150))
        let limit = model.drag(moved,.se,CGSize(width:-800,height:-800),scale:1)
        XCTAssertNotNil(model.result(limit))
        XCTAssertEqual(model.object.pictureCrop,nil)
        var locked = item
        locked.locked = true
        XCTAssertFalse(locked.canDragCrop)
    }

    func testReopeningAndResetOnRotatedFlippedPictures() throws {
        for angle in [0.0,37,90,-90,180] {
            for flip in [true,false] {
                var object = item
                object.pictureAppearance = PictureAppearance(angle:angle,flipHorizontal:flip,flipVertical:true)
                let model = CanvasCrop(object)
                let first = try XCTUnwrap(model.result(CGRect(x:100,y:50,width:200,height:100)))
                let reopened = CanvasCrop(first)
                let p = CGPoint(x:140,y:90)
                XCTAssertEqual(reopened.pagePoint(p).x,model.pagePoint(p).x,accuracy:0.0001)
                XCTAssertEqual(reopened.pagePoint(p).y,model.pagePoint(p).y,accuracy:0.0001)
                let second = try XCTUnwrap(reopened.result(CGRect(x:120,y:40,width:210,height:140)))
                let again = CanvasCrop(second)
                let reset = try XCTUnwrap(again.result(again.full))
                XCTAssertNil(reset.pictureCrop)
                XCTAssertEqual(reset.x,object.x,accuracy:0.0001)
                XCTAssertEqual(reset.y,object.y,accuracy:0.0001)
                XCTAssertEqual(reset.width,object.width,accuracy:0.0001)
                XCTAssertEqual(reset.height,object.height,accuracy:0.0001)
            }
        }
    }

    func testCroppedPixelContentAndPPTX() throws {
        let picture = item
        let id = try XCTUnwrap(picture.imageID)
        let asset = try StudioAsset.make(size:CGSize(width:100,height:50)) { cg,rect in
            cg.setFillColor(gray:0,alpha:1); cg.fill(rect)
            cg.setFillColor(gray:1,alpha:1); cg.fill(CGRect(x:50,y:0,width:50,height:50))
        }
        let model = CanvasCrop(picture)
        let box = model.drag(model.initial,.w,CGSize(width:200,height:0),scale:1)
        let edited = try XCTUnwrap(model.result(box))
        let data = try PictureExport.encode(edited,data:asset.png,format:.png)
        let image = try XCTUnwrap(SlideDrawing.picture(data))
        XCTAssertEqual(image.width,image.height)
        let pixel = try XCTUnwrap(CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.draw(image,in:CGRect(x:0,y:0,width:4,height:4))
        let bytes = try XCTUnwrap(pixel.data).assumingMemoryBound(to:UInt8.self)
        XCTAssertGreaterThan(bytes[20],240)
        XCTAssertEqual(try PictureExport.encode(edited,data:asset.png,format:.original),asset.png)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pptx")
        defer { try? FileManager.default.removeItem(at:url) }
        let deck = Deck(slides:[Slide(objects:[edited])],images:[id:asset.png])
        XCTAssertEqual(try JSONDecoder().decode(Deck.self,from:JSONEncoder().encode(deck)).validated(),deck)
        try PowerPoint.write(deck,to:url)
        let imported = try PowerPoint.read(url,prepareImage:{$0}).deck
        let object = try XCTUnwrap(imported.slides.first?.objects.first)
        XCTAssertEqual(object.pictureCrop,edited.pictureCrop)
        XCTAssertEqual(object.width,edited.width,accuracy:0.01)
    }
}
