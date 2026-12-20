import AppKit
import ImageIO
import UniformTypeIdentifiers

enum PictureExport {
    enum Format { case png, jpeg, original }
    static func type(_ format:Format,_ data:Data) throws -> UTType {
        switch format {
        case .png: return .png
        case .jpeg: return .jpeg
        case .original:
            guard let src = CGImageSourceCreateWithData(data as CFData,nil),
                  let id = CGImageSourceGetType(src),let type = UTType(id as String),
                  type.conforms(to:.image),type.preferredFilenameExtension != nil else {
                throw CocoaError(.fileReadUnknown)
            }
            return type
        }
    }
    static func filename(_ label:String,page:Int,type:UTType) -> String {
        let clean = label.components(separatedBy:CharacterSet(charactersIn:"/:\\").union(.controlCharacters))
            .joined(separator:"-").trimmingCharacters(in:.whitespacesAndNewlines)
        let raw = (clean as NSString).deletingPathExtension
        let stem = ["png","jpg","jpeg","webp","tiff","gif","heic"].contains((clean as NSString).pathExtension.lowercased()) ? raw : clean
        return "第\(page)页-\(stem.isEmpty ? "图片" : String(stem.prefix(48))).\(type.preferredFilenameExtension ?? "png")"
    }
    static func encode(_ object:SlideObject,data:Data,format:Format) throws -> Data {
        guard object.kind == .image, object.movie == nil, let key = object.imageID,
              let picture = SlideDrawing.picture(data) else { throw CocoaError(.fileReadCorruptFile) }
        if format == .original { return data }
        let rect = CGRect(origin:.zero,size:object.frame.size)
        let bounds = object.pictureAppearance?.bounds(of:rect) ?? rect
        guard bounds.width > 0,bounds.height > 0,bounds.width.isFinite,bounds.height.isFinite else { throw CocoaError(.fileReadCorruptFile) }
        let rawScale = max(Double(picture.width)/rect.width,Double(picture.height)/rect.height)
        let factor = min(rawScale,8192/max(bounds.width,bounds.height),sqrt(32_000_000/(bounds.width*bounds.height)))
        let w = max(1,Int((factor*bounds.width).rounded()))
        let h = max(1,Int((factor*bounds.height).rounded()))
        guard let cg = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                 space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        let area = CGRect(x:0,y:0,width:w,height:h)
        cg.clear(area)
        if format == .jpeg { cg.setFillColor(gray:1,alpha:1); cg.fill(area) }
        cg.interpolationQuality = .high
        cg.scaleBy(x:CGFloat(w)/bounds.width,y:CGFloat(h)/bounds.height)
        cg.translateBy(x:-bounds.minX,y:-bounds.minY)
        SlideDrawing.drawPicture(object,in:rect,images:[key:data],context:cg,cachedPicture:{ _,_ in picture })
        let type = try Self.type(format,data)
        let bytes = NSMutableData()
        guard let rendered = cg.makeImage(),
              let writer = CGImageDestinationCreateWithData(bytes,type.identifier as CFString,1,nil)
        else { throw CocoaError(.fileWriteUnknown) }
        let options = [kCGImageDestinationLossyCompressionQuality:0.95] as CFDictionary
        CGImageDestinationAddImage(writer,rendered,format == .jpeg ? options : nil)
        guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
        return bytes as Data
    }
}
