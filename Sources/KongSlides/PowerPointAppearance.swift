import AppKit
import CoreImage

struct SlideGradient: Codable, Equatable {
    struct Stop: Codable, Equatable {
        let position: Double
        let color: String
        let alpha: Double
    }
    let stops: [Stop]
    let angle: Double
    let radial: Bool

    init?(_ node: XMLElement?, context: PowerPointLayout) {
        guard let node, let items = node.child("gsLst")?.children(named: "gs"), (2...256).contains(items.count) else { return nil }
        let colors = items.compactMap { item -> Stop? in
            guard let raw = item.number("pos"), let source = item.elementChildren.first,
                  let color = context.resolvedColor(source) else { return nil }
            return Stop(position: min(1, max(0, raw / 100000)), color: color,
                        alpha: min(1, max(0, (source.child("alpha")?.number("val") ?? 100000) / 100000)))
        }
        guard colors.count == items.count else { return nil }
        stops = colors.sorted { $0.position < $1.position }
        angle = ((node.child("lin")?.number("ang") ?? 0) / 60000).truncatingRemainder(dividingBy: 360)
        radial = node.child("path") != nil
    }
    var valid: Bool {
        (2...256).contains(stops.count) && abs(angle) <= 360 &&
        stops.allSatisfy { (0...1).contains($0.alpha) && (0...1).contains($0.position) &&
            $0.color.utf8.count == 6 && UInt32($0.color, radix: 16) != nil } &&
        stops.map(\.position) == stops.map(\.position).sorted()
    }
    func draw(in rect: CGRect, context: CGContext) {
        guard valid else { return }
        let colors = stops.map { Palette.color($0.color).withAlphaComponent($0.alpha).cgColor }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                       locations: stops.map { CGFloat($0.position) }) else { return }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        if radial {
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: hypot(rect.width, rect.height) / 2, options: options)
        } else {
            let radians = CGFloat(angle * .pi / 180)
            let dx = cos(radians), dy = -sin(radians)
            let extent = (abs(dx) * rect.width + abs(dy) * rect.height) / 2
            context.drawLinearGradient(gradient, start: CGPoint(x: center.x - dx * extent, y: center.y - dy * extent),
                                       end: CGPoint(x: center.x + dx * extent, y: center.y + dy * extent), options: options)
        }
    }
    var xml: String {
        let list = stops.map { item in
            "<a:gs pos=\"\(Int((item.position * 100000).rounded()))\"><a:srgbClr val=\"\(item.color)\"><a:alpha val=\"\(Int((item.alpha * 100000).rounded()))\"/></a:srgbClr></a:gs>"
        }.joined()
        let degrees = Int(((angle + 360).truncatingRemainder(dividingBy: 360) * 60000).rounded())
        let type = radial ? "<a:path path=\"circle\"><a:fillToRect l=\"50000\" r=\"50000\" t=\"50000\" b=\"50000\"/></a:path>" : "<a:lin ang=\"\(degrees)\" scaled=\"0\"/>"
        return "<a:gradFill><a:gsLst>\(list)</a:gsLst>\(type)</a:gradFill>"
    }
}

extension PowerPointLayout {
    func resolvedColor(_ node: XMLElement) -> String? {
        let raw: String?
        switch node.localName {
        case "schemeClr": raw = schemeColor(node)
        case "sysClr": raw = node.value("lastClr")
        case "srgbClr": raw = node.value("val")
        default: return nil
        }
        guard let raw, raw.utf8.count == 6, let rgb = UInt32(raw, radix: 16) else { return nil }
        var values = [16,8,0].map { Double((rgb >> $0) & 255) / 255 }
        for modifier in node.elementChildren {
            guard let v = modifier.number("val") else { continue }
            let f = min(1, max(0, v / 100000))
            switch modifier.localName {
            case "tint": values = values.map { 1 - (1 - $0) * f }
            case "shade", "lumMod": values = values.map { $0 * f }
            case "lumOff": values = values.map { min(1, $0 + f) }
            default: break
            }
        }
        return values.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }
}

struct ImportedBorder: Codable, Equatable {
    var color: String
    var width: Double
    var dash: SlideConnector.Dash? = nil
    var valid: Bool { color.utf8.count == 6 && UInt32(color, radix: 16) != nil && (0...100).contains(width) }
    var xml: String {
        guard width > 0 else { return "<a:noFill/>" }
        let dashXML = (dash != nil && dash != .solid) ? "<a:prstDash val=\"\(dash!.rawValue)\"/>" : ""
        return "<a:solidFill><a:srgbClr val=\"\(color)\"/></a:solidFill>\(dashXML)"
    }
}

enum OfficeDrawing {
    static let shapes: Set<String> = ["rect","roundRect","ellipse","triangle","diamond","rightArrow","leftArrow","upArrow","downArrow","hexagon","chevron"]
    static func path(_ preset: String?, in r: CGRect, cornerRadius: Double? = nil) -> CGPath {
        if preset == "roundRect" || ((preset == nil || preset == "rect") && (cornerRadius ?? 0) > 0) {
            let fraction = cornerRadius.map { min(0.5, max(0, $0)) } ?? (preset == "roundRect" ? 1.0 / 6.0 : 0)
            if fraction <= 0.0001 { return CGPath(rect: r, transform: nil) }
            let radius = min(r.width, r.height) * CGFloat(fraction)
            return CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        if preset == "ellipse" { return CGPath(ellipseIn: r, transform: nil) }
        let points: [(CGFloat, CGFloat)]
        switch preset {
        case "triangle": points = [(0,0),(0.5,1),(1,0)]
        case "diamond": points = [(0,0.5),(0.5,1),(1,0.5),(0.5,0)]
        case "hexagon": points = [(0,0.5),(0.25,1),(0.75,1),(1,0.5),(0.75,0),(0.25,0)]
        case "chevron": points = [(0,0),(0.75,0),(1,0.5),(0.75,1),(0,1),(0.25,0.5)]
        case "leftArrow","rightArrow","downArrow","upArrow":
            let arrow: [(CGFloat,CGFloat)] = [(0,0.25),(0.62,0.25),(0.62,0),(1,0.5),(0.62,1),(0.62,0.75),(0,0.75)]
            points = arrow.map { x,y in
                if preset == "leftArrow" { return (1-x,y) }
                if preset == "upArrow" { return (y,x) }
                if preset == "downArrow" { return (y,1-x) }
                return (x,y)
            }
        default: return CGPath(rect: r, transform: nil)
        }
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: r.minX + $0.0 * r.width, y: r.minY + $0.1 * r.height) })
        path.closeSubpath()
        return path
    }
    private static let ci = CIContext(options: [.cacheIntermediates: false])
    static func adjusted(_ image: CGImage, _ appearance: PictureAppearance?) -> CGImage {
        guard let appearance,
              abs(appearance.brightness ?? 0) > 0.0001 || abs(appearance.contrast ?? 0) > 0.0001 else { return image }
        let input = CIImage(cgImage: image)
        let output = input.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: appearance.brightness ?? 0, kCIInputContrastKey: 1 + (appearance.contrast ?? 0)])
        return ci.createCGImage(output, from: input.extent) ?? image
    }
}
