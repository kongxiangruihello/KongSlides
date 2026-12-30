import Foundation

struct SlideConnector: Codable, Equatable {
    enum Arrow: String, Codable, CaseIterable {
        case none, triangle, arrow, stealth, diamond, oval

        var title: String {
            switch self {
            case .none: "无"
            case .triangle: "实心三角"
            case .arrow: "开放箭头"
            case .stealth: "燕尾箭头"
            case .diamond: "菱形"
            case .oval: "圆形"
            }
        }
    }

    enum Dash: String, Codable, CaseIterable {
        case solid, dash, dot, dashDot, lgDash, lgDashDot, lgDashDotDot, sysDash, sysDot, sysDashDot, sysDashDotDot

        var title: String {
            switch self {
            case .solid: "实线"
            case .dash, .sysDash: "虚线"
            case .dot, .sysDot: "点线"
            case .dashDot, .sysDashDot: "点划线"
            case .lgDash: "长虚线"
            case .lgDashDot: "长点划线"
            case .lgDashDotDot, .sysDashDotDot: "双点划线"
            }
        }

        var pattern: [CGFloat] {
            switch self {
            case .solid: []
            case .dash: [4, 3]
            case .dot: [1, 3]
            case .dashDot: [4, 3, 1, 3]
            case .lgDash: [8, 3]
            case .lgDashDot: [8, 3, 1, 3]
            case .lgDashDotDot: [8, 3, 1, 3, 1, 3]
            case .sysDash: [3, 1]
            case .sysDot: [1, 1]
            case .sysDashDot: [3, 1, 1, 1]
            case .sysDashDotDot: [3, 1, 1, 1, 1, 1]
            }
        }
    }

    enum Routing: String, Codable, CaseIterable {
        case straight
        case elbow
        case curved

        var title: String {
            switch self {
            case .straight: return "直线"
            case .elbow: return "正交折线"
            case .curved: return "平滑曲线"
            }
        }

        var powerPointPreset: String {
            switch self {
            case .straight: return "straightConnector1"
            case .elbow: return "bentConnector3"
            case .curved: return "curvedConnector3"
            }
        }

        static func fromPowerPointPreset(_ preset: String?) -> Self? {
            switch preset ?? "straightConnector1" {
            case "line", "lineInv", "straightConnector1":
                return .straight
            case "bentConnector2", "bentConnector3", "bentConnector4", "bentConnector5":
                return .elbow
            case "curvedConnector2", "curvedConnector3", "curvedConnector4", "curvedConnector5":
                return .curved
            default:
                return nil
            }
        }
    }

    struct Attachment: Codable, Equatable {
        enum Edge: Int, Codable, CaseIterable {
            case top = 0, left, bottom, right

            var opposite: Self {
                switch self {
                case .top: return .bottom
                case .bottom: return .top
                case .left: return .right
                case .right: return .left
                }
            }

            var isHorizontal: Bool {
                self == .left || self == .right
            }

            var outwardVector: CGPoint {
                switch self {
                case .top: return CGPoint(x: 0, y: -1)
                case .bottom: return CGPoint(x: 0, y: 1)
                case .left: return CGPoint(x: -1, y: 0)
                case .right: return CGPoint(x: 1, y: 0)
                }
            }

            var directionTitle: String {
                switch self {
                case .top: return "上方"
                case .left: return "左侧"
                case .bottom: return "下方"
                case .right: return "右侧"
                }
            }

            func point(in rect: CGRect, angle: Double = 0) -> CGPoint {
                let raw: CGPoint = switch self {
                case .top: CGPoint(x: rect.midX, y: rect.minY)
                case .left: CGPoint(x: rect.minX, y: rect.midY)
                case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
                case .right: CGPoint(x: rect.maxX, y: rect.midY)
                }
                guard angle != 0 else { return raw }
                let radians = CGFloat(angle * .pi / 180)
                let dx = raw.x - rect.midX
                let dy = raw.y - rect.midY
                return CGPoint(
                    x: rect.midX + dx * cos(radians) - dy * sin(radians),
                    y: rect.midY + dx * sin(radians) + dy * cos(radians)
                )
            }
        }

        let objectID: UUID
        let edge: Edge

        static func nearest(on target: SlideObject, to point: CGPoint) -> Self {
            let angle = target.pictureAppearance?.angle ?? 0
            let edge = Edge.allCases.min { left, right in
                let a = left.point(in: target.frame, angle: angle)
                let b = right.point(in: target.frame, angle: angle)
                return hypot(a.x - point.x, a.y - point.y) < hypot(b.x - point.x, b.y - point.y)
            } ?? .top
            return Self(objectID: target.id, edge: edge)
        }
    }

    struct SnapCandidate: Equatable {
        let point: CGPoint
        let attachment: Attachment
    }

    static func anchorCandidates(among objects: [SlideObject], excluding: UUID, hidden: Set<UUID> = []) -> [SnapCandidate] {
        var result: [SnapCandidate] = []
        for object in objects where object.id != excluding && object.kind == .rectangle && !hidden.contains(object.id) {
            let angle = object.pictureAppearance?.angle ?? 0
            for edge in Attachment.Edge.allCases {
                result.append(SnapCandidate(
                    point: edge.point(in: object.frame, angle: angle),
                    attachment: Attachment(objectID: object.id, edge: edge)
                ))
            }
        }
        return result
    }

    static func magneticSnap(to point: CGPoint, among objects: [SlideObject], excluding: UUID,
                             hidden: Set<UUID> = [], radius: CGFloat = 22) -> SnapCandidate? {
        var best: (candidate: SnapCandidate, distance: CGFloat)?
        for candidate in anchorCandidates(among: objects, excluding: excluding, hidden: hidden) {
            let dist = CGFloat(hypot(candidate.point.x - point.x, candidate.point.y - point.y))
            guard dist <= radius else { continue }
            if let current = best {
                if dist < current.distance { best = (candidate, dist) }
            } else {
                best = (candidate, dist)
            }
        }
        return best?.candidate
    }

    static func snappedEndpoint(from fixed: CGPoint, to proposed: CGPoint, among objects: [SlideObject],
                                excluding: UUID, hidden: Set<UUID> = [],
                                magnetic: Bool = true, constrainAngle: Bool = false,
                                radius: CGFloat = 22) -> (point: CGPoint, attachment: Attachment?) {
        if magnetic, let hit = magneticSnap(to: proposed, among: objects, excluding: excluding, hidden: hidden, radius: radius) {
            return (hit.point, hit.attachment)
        }
        if constrainAngle {
            let dx = Double(proposed.x - fixed.x)
            let dy = Double(proposed.y - fixed.y)
            let length = hypot(dx, dy)
            guard length > 1 else { return (proposed, nil) }
            let rawAngle = atan2(dy, dx)
            let snappedAngle = (rawAngle / (.pi / 4)).rounded() * (.pi / 4)
            let point = CGPoint(x: fixed.x + CGFloat(cos(snappedAngle) * length),
                                y: fixed.y + CGFloat(sin(snappedAngle) * length))
            return (point, nil)
        }
        return (proposed, nil)
    }

    var startAttachment: Attachment?
    var endAttachment: Attachment?

    var startX = 0.0
    var startY = 0.5
    var endX = 1.0
    var endY = 0.5
    var weight = 2.0
    var startArrow: Arrow = .none
    var endArrow: Arrow = .none
    var dash: Dash = .solid
    var route: Routing? = nil

    var routing: Routing {
        get { route ?? .straight }
        set { route = newValue == .straight ? nil : newValue }
    }

    var isValid: Bool {
        (0.25...96).contains(weight) &&
            [startX, startY, endX, endY].allSatisfy { (0...1).contains($0) } &&
            (startX != endX || startY != endY)
    }

    func endpoints(in rect: CGRect) -> (start: CGPoint, end: CGPoint) {
        (CGPoint(x: rect.minX + startX * rect.width, y: rect.minY + startY * rect.height),
         CGPoint(x: rect.minX + endX * rect.width, y: rect.minY + endY * rect.height))
    }

    func elbowPoints(in rect: CGRect) -> [CGPoint] {
        let (start, end) = endpoints(in: rect)
        let raw: [CGPoint]
        if let se = startAttachment?.edge, let ee = endAttachment?.edge, se.isHorizontal != ee.isHorizontal {
            let corner = se.isHorizontal ? CGPoint(x: end.x, y: start.y) : CGPoint(x: start.x, y: end.y)
            raw = [start, corner, end]
        } else {
            let preferHorizontal = startAttachment?.edge.isHorizontal ?? (abs(end.x - start.x) >= abs(end.y - start.y))
            if preferHorizontal {
                let midX = (start.x + end.x) / 2
                raw = [start, CGPoint(x: midX, y: start.y), CGPoint(x: midX, y: end.y), end]
            } else {
                let midY = (start.y + end.y) / 2
                raw = [start, CGPoint(x: start.x, y: midY), CGPoint(x: end.x, y: midY), end]
            }
        }
        var deduped: [CGPoint] = []
        for pt in raw {
            if let last = deduped.last, hypot(pt.x - last.x, pt.y - last.y) < 0.25 {
                continue
            }
            deduped.append(pt)
        }
        if deduped.count < 2 { return [start, end] }
        deduped[0] = start
        deduped[deduped.count - 1] = end
        return deduped
    }

    func curveControls(in rect: CGRect) -> (start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint) {
        let (start, end) = endpoints(in: rect)
        let dist = CGFloat(hypot(end.x - start.x, end.y - start.y))
        let span = max(20, dist * 0.42)
        let preferHorizontal = abs(end.x - start.x) >= abs(end.y - start.y)
        let dir1 = startAttachment?.edge.outwardVector ?? (
            preferHorizontal
                ? CGPoint(x: end.x >= start.x ? 1 : -1, y: 0)
                : CGPoint(x: 0, y: end.y >= start.y ? 1 : -1)
        )
        let dir2 = endAttachment?.edge.outwardVector ?? (
            preferHorizontal
                ? CGPoint(x: start.x >= end.x ? 1 : -1, y: 0)
                : CGPoint(x: 0, y: start.y >= end.y ? 1 : -1)
        )
        return (
            start: start,
            control1: CGPoint(x: start.x + dir1.x * span, y: start.y + dir1.y * span),
            control2: CGPoint(x: end.x + dir2.x * span, y: end.y + dir2.y * span),
            end: end
        )
    }

    static func object(from start: CGPoint, to end: CGPoint, style: Self = .init(), color: String = Palette.ink) -> SlideObject? {
        guard [start.x, start.y, end.x, end.y].allSatisfy({ abs($0) <= 20_000 }), start != end else { return nil }
        let width = max(16, abs(end.x - start.x))
        let height = max(16, abs(end.y - start.y))
        guard width <= 10_000, height <= 10_000 else { return nil }
        let x = (start.x + end.x - width) / 2
        let y = (start.y + end.y - height) / 2
        guard abs(x) <= 10_000, abs(y) <= 10_000 else { return nil }
        var line = style
        func ratio(_ coordinate: CGFloat, offset: CGFloat, extent: CGFloat) -> Double {
            Double(min(1, max(0, (coordinate - offset) / extent)))
        }
        line.startX = ratio(start.x, offset: x, extent: width)
        line.startY = ratio(start.y, offset: y, extent: height)
        line.endX = ratio(end.x, offset: x, extent: width)
        line.endY = ratio(end.y, offset: y, extent: height)
        guard line.isValid else { return nil }
        return SlideObject(kind: .connector, x: x, y: y, width: width, height: height,
                           color: color, connector: line)
    }
}


extension Slide {
    mutating func resolveConnectorAttachments() {
        guard objects.contains(where: { $0.connector?.startAttachment != nil || $0.connector?.endAttachment != nil }) else { return }
        let rectangles = Dictionary(
            objects.filter { $0.kind == .rectangle }.map { ($0.id, ($0.frame, $0.pictureAppearance?.angle ?? 0)) },
            uniquingKeysWith: { first, _ in first }
        )
        for index in objects.indices {
            let object = objects[index]
            guard var line = object.connector, line.startAttachment != nil || line.endAttachment != nil else { continue }
            var ends = line.endpoints(in: object.frame)
            func connection(_ attachment: SlideConnector.Attachment?) -> CGPoint? {
                guard let attachment, let target = rectangles[attachment.objectID] else { return nil }
                return attachment.edge.point(in: target.0, angle: target.1)
            }
            if let start = connection(line.startAttachment) { ends.start = start }
            else { line.startAttachment = nil }
            if let end = connection(line.endAttachment) { ends.end = end }
            else { line.endAttachment = nil }

            if let resized = SlideConnector.object(from: ends.start, to: ends.end, style: line, color: object.color) {
                objects[index].x = resized.x
                objects[index].y = resized.y
                objects[index].width = resized.width
                objects[index].height = resized.height
                objects[index].connector = resized.connector
            } else {
                objects[index].connector = line
            }
        }
    }

    @discardableResult
    mutating func extendFlowShape(
        from sourceID: UUID,
        direction: SlideConnector.Attachment.Edge,
        gap: Double = 84,
        canvas: SlideCanvas = .widescreen
    ) -> UUID? {
        guard let source = objects.first(where: { $0.id == sourceID && $0.kind == .rectangle && !$0.isLocked }) else {
            return nil
        }
        var target = source
        target.id = UUID()
        target.groupID = nil
        target.nestedGroups = nil
        target.sourceShapeID = nil
        target.sourceGroups = nil
        target.objectName = nil
        switch direction {
        case .right:
            target.x = source.x + source.width + gap
            target.y = source.y
        case .left:
            target.x = source.x - source.width - gap
            target.y = source.y
        case .bottom:
            target.x = source.x
            target.y = source.y + source.height + gap
        case .top:
            target.x = source.x
            target.y = source.y - source.height - gap
        }
        let maxX = max(16.0, Double(canvas.width) - target.width - 16.0)
        let maxY = max(16.0, Double(canvas.height) - target.height - 16.0)
        target.x = min(maxX, max(16.0, target.x))
        target.y = min(maxY, max(16.0, target.y))
        if abs(target.x - source.x) < 4 && abs(target.y - source.y) < 4 {
            target.x = min(maxX, source.x + 32)
            target.y = min(maxY, source.y + 32)
        }
        if target.hasShapeText == true {
            target.text = "下一节点"
            target.textRuns = nil
        }

        let startPt = direction.point(in: source.frame, angle: source.pictureAppearance?.angle ?? 0)
        let endEdge = direction.opposite
        var endPt = endEdge.point(in: target.frame, angle: target.pictureAppearance?.angle ?? 0)
        if startPt == endPt {
            endPt.x += 12
        }
        let lineColor = source.outline?.color ?? (source.hollow == true ? source.color : Palette.ink)
        let connectorStyle = SlideConnector(
            startAttachment: .init(objectID: source.id, edge: direction),
            endAttachment: .init(objectID: target.id, edge: endEdge),
            weight: 2.2,
            startArrow: .none,
            endArrow: .triangle,
            dash: .solid,
            route: .elbow
        )
        objects.append(target)
        if let connectorObject = SlideConnector.object(from: startPt, to: endPt, style: connectorStyle, color: lineColor) {
            objects.append(connectorObject)
        }
        resolveConnectorAttachments()
        return target.id
    }
}
