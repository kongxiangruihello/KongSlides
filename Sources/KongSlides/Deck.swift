import AppKit
import ImageIO
import CoreText
import SwiftUI
import UniformTypeIdentifiers

extension Palette {
    static func color(_ hex: String) -> NSColor {
        let rgb = Int(hex, radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

extension UTType {
    static let slidePowerPoint = UTType(filenameExtension: "pptx") ??
        UTType(importedAs: "org.openxmlformats.presentationml.presentation", conformingTo: .data)
    static let kongSlides = UTType(exportedAs: "com.kongslides.deck", conformingTo: .data)
}

struct SlidesDocument {
    var deck = Deck()

    static func readNative(_ url: URL) throws -> Self {
        Self(deck:try NativeReader.read(url).deck)
    }

    func writeNative(to url: URL) throws {
        try NativeWriter.write(deck.validated(), to: url)
    }
}

enum SlideDrawing {
    static func draw(_ slide: Slide, images: [UUID: Data], in context: CGContext, canvas: SlideCanvas = .widescreen,
                     motion: [UUID:Double] = [:], minds:[UUID:MindScene] = [:],
                     cachedPicture: ((Data, UUID) -> CGImage?)? = nil) {
        // PDF and the SwiftUI canvas both enter here in bottom-left coordinates.
        let height = canvas.height
        context.setFillColor(Palette.color(slide.background).cgColor)
        context.fill(CGRect(origin: .zero, size: canvas.size))
        slide.gradient?.draw(in: CGRect(origin: .zero, size: canvas.size), context: context)
        for object in slide.objects {
            let rect = CGRect(x: object.x, y: Double(height) - object.y - object.height,
                              width: object.width, height: object.height)
            context.saveGState()
            defer { context.restoreGState() }
            if let opacity = motion[object.id] {
                context.setAlpha(opacity)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            defer { if motion[object.id] != nil { context.endTransparencyLayer() } }
            if object.kind != .image, let appearance = object.pictureAppearance {
                context.translateBy(x: rect.midX, y: rect.midY)
                context.rotate(by: -appearance.clockwiseRadians)
                context.scaleBy(x: appearance.flipHorizontal ? -1 : 1, y: appearance.flipVertical ? -1 : 1)
                context.translateBy(x: -rect.midX, y: -rect.midY)
            }
            switch object.kind {
            case .rectangle:
                context.setFillColor(Palette.color(object.color).cgColor)
                let path = OfficeDrawing.path(object.presetShape, in: rect, cornerRadius: object.cornerRadius)
                if object.hollow != true { context.addPath(path); context.fillPath() }
                if let border = object.outline, border.width > 0 {
                    context.saveGState()
                    context.setLineWidth(border.width)
                    context.setStrokeColor(Palette.color(border.color).cgColor)
                    if let dash = border.dash, dash != .solid {
                        context.setLineDash(phase: 0, lengths: dash.pattern.map { $0 * border.width })
                    }
                    context.addPath(path)
                    context.strokePath()
                    context.restoreGState()
                }
                if object.hasShapeText == true && !object.text.isEmpty {
                    drawText(object.asTextRenderObject, in: rect, context: context)
                }
            case .image:
                drawPicture(object,in:rect,images:images,context:context,minds:minds,cachedPicture:cachedPicture)
            case .text:
                drawText(object, in: rect, context: context)
            case .connector:
                if let line = object.connector { drawConnector(line, object: object, canvasHeight: height, context: context) }
            case .table:
                if let table = object.table { drawTable(table, in: rect, context: context) }
            }
        }
        if let citation = slide.citation, !citation.reference.isEmpty {
            let text = SlideObject(text: String(citation.reference.prefix(130)), fontSize: 12)
            let inset = min(16.0, canvas.width / 8)
            drawText(text, in: CGRect(x: inset, y: 2, width: canvas.width - inset * 2, height: 23), context: context)
        }
    }

    static func drawPicture(_ object:SlideObject,in rect:CGRect,images:[UUID:Data],context:CGContext,
                            minds:[UUID:MindScene] = [:],cachedPicture:((Data,UUID)->CGImage?)? = nil) {
        context.saveGState()
        if let appearance = object.pictureAppearance {
            context.setAlpha(appearance.opacity)
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: -appearance.clockwiseRadians)
            context.scaleBy(x: appearance.flipHorizontal ? -1 : 1, y: appearance.flipVertical ? -1 : 1)
            context.translateBy(x: -rect.midX, y: -rect.midY)
        }
        context.clip(to: rect)
        if let shape = object.presetShape {
            context.addPath(OfficeDrawing.path(shape, in:rect, cornerRadius: object.cornerRadius))
            context.clip()
        }
        let target = object.pictureCrop?.imageRect(inside: rect) ?? rect
        if let scene = minds[object.id] {
            context.translateBy(x:target.minX,y:target.minY)
            context.scaleBy(x:target.width/960,y:target.height/540)
            scene.draw(context)
        } else if let data = object.vectorPDF,
           (object.pictureAppearance?.brightness ?? 0) == 0, (object.pictureAppearance?.contrast ?? 0) == 0,
           let provider = CGDataProvider(data:data as CFData), let doc = CGPDFDocument(provider),
           let page = doc.page(at:1) {
            context.concatenate(page.getDrawingTransform(.mediaBox, rect:target, rotate:0, preserveAspectRatio:false))
            context.drawPDFPage(page)
        } else if let id = object.imageID, let data = images[id], let image = cachedPicture?(data,id) ?? picture(data) {
            context.draw(OfficeDrawing.adjusted(image, object.pictureAppearance), in: target)
        }
        context.restoreGState()
    }

    private static func drawConnector(_ line: SlideConnector, object: SlideObject, canvasHeight: CGFloat, context: CGContext) {
        func flip(_ pt: CGPoint) -> CGPoint { CGPoint(x: pt.x, y: canvasHeight - pt.y) }
        let color = Palette.color(object.color).cgColor
        context.saveGState()
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(line.weight)
        context.setLineDash(phase: 0, lengths: line.dash.pattern.map { $0 * line.weight })
        let startTip: CGPoint
        let startToward: CGPoint
        let endTip: CGPoint
        let endToward: CGPoint
        switch line.routing {
        case .straight:
            let ends = line.endpoints(in: object.frame)
            let s = flip(ends.start)
            let e = flip(ends.end)
            context.move(to: s)
            context.addLine(to: e)
            context.strokePath()
            startTip = s; startToward = e
            endTip = e; endToward = s
        case .elbow:
            let pts = line.elbowPoints(in: object.frame).map(flip)
            context.move(to: pts[0])
            for pt in pts.dropFirst() { context.addLine(to: pt) }
            context.strokePath()
            startTip = pts[0]
            startToward = pts.count > 1 ? pts[1] : pts[0]
            endTip = pts[pts.count - 1]
            endToward = pts.count > 1 ? pts[pts.count - 2] : pts[0]
        case .curved:
            let curve = line.curveControls(in: object.frame)
            let s = flip(curve.start)
            let c1 = flip(curve.control1)
            let c2 = flip(curve.control2)
            let e = flip(curve.end)
            context.move(to: s)
            context.addCurve(to: e, control1: c1, control2: c2)
            context.strokePath()
            startTip = s; startToward = c1
            endTip = e; endToward = c2
        }
        context.setLineDash(phase: 0, lengths: [])
        drawArrow(line.startArrow, tip: startTip, toward: startToward, weight: line.weight, context: context)
        drawArrow(line.endArrow, tip: endTip, toward: endToward, weight: line.weight, context: context)
        context.restoreGState()
    }

    private static func drawArrow(_ arrow: SlideConnector.Arrow, tip: CGPoint, toward: CGPoint,
                                  weight: CGFloat, context: CGContext) {
        let distance = hypot(toward.x - tip.x, toward.y - tip.y)
        guard arrow != .none, distance > 0 else { return }
        let length = min(distance / 2, max(6, weight * 3.5))
        let radius = length * 0.46
        context.saveGState()
        context.translateBy(x: tip.x, y: tip.y)
        context.rotate(by: atan2(toward.y - tip.y, toward.x - tip.x))
        if arrow == .oval {
            context.fillEllipse(in: CGRect(x: 0, y: -radius, width: length, height: radius * 2))
        } else {
            let edge = arrow == .diamond ? length / 2 : length
            context.move(to: CGPoint(x: edge, y: radius))
            context.addLine(to: .zero)
            context.addLine(to: CGPoint(x: edge, y: -radius))
            if arrow == .arrow {
                context.setLineJoin(.round)
                context.strokePath()
            } else {
                if arrow == .diamond || arrow == .stealth {
                    context.addLine(to: CGPoint(x: arrow == .diamond ? length : length * 0.72, y: 0))
                }
                context.closePath()
                context.fillPath()
            }
        }
        context.restoreGState()
    }

    private static func drawText(_ object: SlideObject, in rect: CGRect, context: CGContext) {
        SlideText.draw(object, in: rect, context: context)
    }

    private static func drawTable(_ table: SlideTable, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.clip(to: rect)
        context.setLineWidth(0.6)
        context.setStrokeColor(Palette.color("D2DAE6").cgColor)
        let columns = SlideTable.edges(table.columns, across: rect.width)
        let rows = SlideTable.edges(table.rows, across: rect.height)
        for cell in table.cells {
            let area = CGRect(x: rect.minX + columns[cell.column], y: rect.maxY - rows[cell.row + cell.rowSpan],
                              width: columns[cell.column + cell.columnSpan] - columns[cell.column],
                              height: rows[cell.row + cell.rowSpan] - rows[cell.row])
            if let color = cell.fill {
                context.setFillColor(Palette.color(color).cgColor)
                context.fill(area)
            }
            context.saveGState()
            if let borders = cell.borders {
                let tl = CGPoint(x: area.minX, y: area.maxY), tr = CGPoint(x: area.maxX, y: area.maxY)
                let bl = CGPoint(x: area.minX, y: area.minY), br = CGPoint(x: area.maxX, y: area.minY)
                for (edge, a, b) in [("lnL",tl,bl),("lnR",tr,br),("lnT",tl,tr),("lnB",bl,br)] {
                    let border = borders[edge] ?? ImportedBorder(color: "D2DAE6", width: 0.6)
                    if border.width <= 0 { continue }
                    context.setStrokeColor(Palette.color(border.color).cgColor)
                    context.setLineWidth(border.width)
                    if let dash = border.dash, dash != .solid {
                        context.setLineDash(phase: 0, lengths: dash.pattern.map { $0 * border.width })
                    } else {
                        context.setLineDash(phase: 0, lengths: [])
                    }
                    context.strokeLineSegments(between: [a,b])
                }
            } else { context.stroke(area) }
            context.restoreGState()
            if !cell.text.isEmpty { drawText(cell.textObject, in: area, context: context) }
        }
        context.restoreGState()
    }

    static func picture(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func drawInk(_ strokes: [PresentationStroke], canvas: SlideCanvas = .widescreen, in context: CGContext) {
        guard !strokes.isEmpty else { return }
        for stroke in strokes where !stroke.points.isEmpty {
            let pts = stroke.points.map {
                CGPoint(x: $0.x * canvas.width, y: canvas.height * (1.0 - $0.y))
            }
            let cgColor = Palette.color(stroke.color).cgColor
            let width = max(1.0, CGFloat(stroke.width))
            context.saveGState()
            if stroke.opacity < 0.999 {
                context.setAlpha(max(0.05, min(1.0, stroke.opacity)))
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            context.setStrokeColor(cgColor)
            context.setFillColor(cgColor)
            context.setLineWidth(width)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            if pts.count == 1 {
                context.fillEllipse(in: CGRect(x: pts[0].x - width / 2, y: pts[0].y - width / 2, width: width, height: width))
            } else {
                context.move(to: pts[0])
                for pt in pts.dropFirst() { context.addLine(to: pt) }
                context.strokePath()
            }
            if stroke.opacity < 0.999 {
                context.endTransparencyLayer()
            }
            context.restoreGState()
        }
    }

    static func pdf(_ deck: Deck, includeBackups: Bool = true, to url: URL) throws {
        try annotatedPDF(deck, annotations: [:], onlyAnnotatedPages: false, includeBackups: includeBackups, to: url)
    }

    static func annotatedPDF(_ deck: Deck, annotations: [UUID: [PresentationStroke]],
                             onlyAnnotatedPages: Bool = false, includeBackups: Bool = true, to url: URL) throws {
        var pages = try deck.pagesForPDF(includeBackups: includeBackups)
        if onlyAnnotatedPages {
            pages = pages.filter { !(annotations[$0.element.id] ?? []).isEmpty }
            guard !pages.isEmpty else { throw SlideExportError.noAnnotatedPages }
        }
        guard let buffer = CFDataCreateMutable(nil, 0),
              let consumer = CGDataConsumer(data: buffer) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var page = CGRect(origin: .zero, size: deck.pageCanvas.size)
        guard let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for (_, slide) in pages {
            context.beginPDFPage(nil)
            draw(slide, images: deck.images, in: context, canvas: deck.pageCanvas)
            if let strokes = annotations[slide.id], !strokes.isEmpty {
                drawInk(strokes, canvas: deck.pageCanvas, in: context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        try (buffer as Data).write(to: url, options: .atomic)
    }
}
