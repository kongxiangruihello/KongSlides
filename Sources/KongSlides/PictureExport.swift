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

    static func renderSlidePNG(
        _ slide: Slide,
        images: [UUID: Data],
        canvas: SlideCanvas = .widescreen,
        scale: Double = 2.0,
        hideTeacherOnly: Bool = false,
        ink: [PresentationStroke] = []
    ) throws -> Data {
        let clampedScale = min(4.0, max(0.5, scale))
        let w = max(1, Int((Double(canvas.width) * clampedScale).rounded()))
        let h = max(1, Int((Double(canvas.height) * clampedScale).rounded()))
        guard let cg = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        cg.interpolationQuality = .high
        cg.scaleBy(x: CGFloat(w) / canvas.width, y: CGFloat(h) / canvas.height)
        var renderedSlide = slide
        if hideTeacherOnly {
            renderedSlide.objects.removeAll { $0.teacherOnly == true }
        }
        SlideDrawing.draw(renderedSlide, images: images, in: cg, canvas: canvas)
        if !ink.isEmpty {
            SlideDrawing.drawInk(ink, canvas: canvas, in: cg)
        }
        let bytes = NSMutableData()
        guard let cgImage = cg.makeImage(),
              let writer = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(writer, cgImage, nil)
        guard CGImageDestinationFinalize(writer) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return bytes as Data
    }

    static func exportDeckPNGs(
        _ deck: Deck,
        slideIDs: Set<UUID>? = nil,
        includeBackups: Bool = false,
        hideTeacherOnly: Bool = false,
        annotations: [UUID: [PresentationStroke]] = [:],
        scale: Double = 2.0,
        in folder: URL,
        baseName: String
    ) throws -> URL {
        let targetDeck = hideTeacherOnly ? deck.studentCopy(hideTeacherContent: true, includeBackups: true) : deck
        let pages: [(offset: Int, element: Slide)]
        if let slideIDs, !slideIDs.isEmpty {
            pages = targetDeck.slides.enumerated().filter { slideIDs.contains($0.element.id) }
        } else {
            pages = targetDeck.slides.enumerated().filter {
                (includeBackups || !$0.element.isBackup) && (!hideTeacherOnly || $0.element.teacherOnly != true)
            }
        }
        guard !pages.isEmpty else { throw SlideExportError.noRegularPages }

        let disallowed = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        let safeBase = String(baseName.components(separatedBy: disallowed).joined(separator: "-").prefix(40))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let stem = safeBase.isEmpty ? "课件" : safeBase
        let files = FileManager.default
        let tempDir = folder.appendingPathComponent(".KongSlidesPNG-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: tempDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: tempDir) }

        for (_, pair) in pages.enumerated() {
            let pageNumber = pair.offset + 1
            let rawTitle = pair.element.title
                .components(separatedBy: disallowed)
                .joined(separator: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = rawTitle.isEmpty ? "幻灯片" : String(rawTitle.prefix(28))
            let name = String(format: "%03d-%@.png", pageNumber, cleanTitle)
            let png = try renderSlidePNG(
                pair.element,
                images: targetDeck.images,
                canvas: targetDeck.pageCanvas,
                scale: scale,
                hideTeacherOnly: hideTeacherOnly,
                ink: annotations[pair.element.id] ?? []
            )
            try png.write(to: tempDir.appendingPathComponent(name), options: .atomic)
        }

        for number in 1...100 {
            let suffix = number == 1 ? "" : "-\(number)"
            let destination = folder.appendingPathComponent("\(stem)-高清图片\(suffix)", isDirectory: true)
            do {
                try files.moveItem(at: tempDir, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
