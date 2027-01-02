import AppKit
import SwiftUI

struct MultiObjectResizeSnapshot: Equatable {
    var frame: CGRect
    var fontScale: Double = 1.0
}

enum ActiveObjectTransform: Equatable {
    case resize(id: UUID, frame: CGRect)
    case multiResize(primaryID: UUID, items: [UUID: MultiObjectResizeSnapshot])
    case rotate(id: UUID, angle: Double)
    case connector(
        id: UUID,
        start: CGPoint,
        end: CGPoint,
        startAttachment: SlideConnector.Attachment?,
        endAttachment: SlideConnector.Attachment?
    )
    case tableTracks(id: UUID, columns: [Double], rows: [Double])

    var objectID: UUID {
        switch self {
        case .resize(let id, _), .multiResize(let id, _), .rotate(let id, _), .connector(let id, _, _, _, _), .tableTracks(let id, _, _):
            return id
        }
    }

    func involves(_ id: UUID) -> Bool {
        switch self {
        case .multiResize(let primary, let items):
            return primary == id || items[id] != nil
        default:
            return objectID == id
        }
    }
}

extension SlideObject {
    mutating func scaleTextSizes(by ratio: Double) {
        guard ratio.isFinite, abs(ratio - 1.0) > 0.001 else { return }
        func scaled(_ size: Double) -> Double {
            let raw = min(200, max(8, size * ratio))
            return (raw * 10).rounded() / 10
        }
        switch kind {
        case .text:
            fontSize = scaled(fontSize)
            if var runs = textRuns {
                for i in runs.indices {
                    if let s = runs[i].size { runs[i].size = scaled(s) }
                }
                textRuns = runs
            }
        case .rectangle where hasShapeText == true:
            var renderObj = asTextRenderObject
            renderObj.scaleTextSizes(by: ratio)
            syncFromTextRenderObject(renderObj)
        case .table:
            if var tbl = table {
                for i in tbl.cells.indices {
                    tbl.cells[i].fontSize = scaled(tbl.cells[i].fontSize)
                    if var runs = tbl.cells[i].textRuns {
                        for r in runs.indices {
                            if let s = runs[r].size { runs[r].size = scaled(s) }
                        }
                        tbl.cells[i].textRuns = runs
                    }
                }
                table = tbl
            }
        default:
            break
        }
    }

    mutating func applyScaledFrameAndFont(_ frame: CGRect, fontScale: Double = 1.0) {
        x = min(10_000, max(-10_000, Double(frame.minX)))
        y = min(10_000, max(-10_000, Double(frame.minY)))
        width = min(10_000, max(1, Double(frame.width)))
        height = min(10_000, max(1, Double(frame.height)))
        if abs(fontScale - 1.0) > 0.001 {
            scaleTextSizes(by: fontScale)
        }
    }
}

extension Slide {
    mutating func applyCanvasTransform(_ transform: ActiveObjectTransform) {
        switch transform {
        case .multiResize(_, let items):
            for idx in objects.indices {
                guard let spec = items[objects[idx].id] else { continue }
                objects[idx].applyScaledFrameAndFont(spec.frame, fontScale: spec.fontScale)
            }
            return
        default:
            break
        }
        guard let idx = objects.firstIndex(where: { $0.id == transform.objectID }) else { return }
        switch transform {
        case .resize(_, let frame):
            objects[idx].applyScaledFrameAndFont(frame)
        case .multiResize:
            break
        case .rotate(_, let angle):
            var appearance = objects[idx].pictureAppearance ?? .init()
            appearance.angle = min(360, max(-360, angle))
            objects[idx].pictureAppearance = appearance == .init() ? nil : appearance
        case .connector(_, let start, let end, let startAttachment, let endAttachment):
            guard var style = objects[idx].connector else { return }
            style.startAttachment = startAttachment
            style.endAttachment = endAttachment
            if let rebuilt = SlideConnector.object(from: start, to: end, style: style, color: objects[idx].color) {
                objects[idx].x = rebuilt.x
                objects[idx].y = rebuilt.y
                objects[idx].width = rebuilt.width
                objects[idx].height = rebuilt.height
                objects[idx].connector = rebuilt.connector
            }
        case .tableTracks(_, let columns, let rows):
            guard var table = objects[idx].table,
                  columns.count == table.columns.count,
                  rows.count == table.rows.count else { return }
            table.columns = columns
            table.rows = rows
            if table.occupancy != nil {
                objects[idx].table = table
            }
        }
    }
}

// MARK: - Connector Canvas Endpoint Handles & Magnetic Snapping

struct SlideConnectorHandles: View {
    let object: SlideObject
    let allObjects: [SlideObject]
    let hiddenObjects: Set<UUID>
    let scale: CGFloat
    let snapEnabled: Bool
    let preview: (ActiveObjectTransform?) -> Void
    let commit: (CGPoint, CGPoint, SlideConnector.Attachment?, SlideConnector.Attachment?) -> Void

    @State private var draggingStart: Bool?
    @State private var draftPoint: CGPoint?
    @State private var draftAttachment: SlideConnector.Attachment?

    var body: some View {
        if let line = object.connector {
            let baseEnds = line.endpoints(in: object.frame)
            let currentStart = draggingStart == true ? (draftPoint ?? baseEnds.start) : baseEnds.start
            let currentEnd = draggingStart == false ? (draftPoint ?? baseEnds.end) : baseEnds.end
            let currentStartAttachment = draggingStart == true ? draftAttachment : line.startAttachment
            let currentEndAttachment = draggingStart == false ? draftAttachment : line.endAttachment
            let candidates = draggingStart != nil
                ? SlideConnector.anchorCandidates(among: allObjects, excluding: object.id, hidden: hiddenObjects)
                : []

            ZStack(alignment: .topLeading) {
                ForEach(Array(candidates.enumerated()), id: \.offset) { _, candidate in
                    let isSnapped = draftAttachment == candidate.attachment
                    Circle()
                        .fill(isSnapped ? Color.green : Color.accentColor.opacity(0.25))
                        .overlay(
                            Circle().strokeBorder(isSnapped ? Color.white : Color.accentColor, lineWidth: 1.5)
                        )
                        .frame(width: isSnapped ? 12 : 8, height: isSnapped ? 12 : 8)
                        .position(x: candidate.point.x * scale, y: candidate.point.y * scale)
                        .allowsHitTesting(false)
                }

                endpointKnob(
                    isStart: true,
                    point: currentStart,
                    attached: currentStartAttachment != nil,
                    fixedOther: baseEnds.end,
                    baseLine: line
                )

                endpointKnob(
                    isStart: false,
                    point: currentEnd,
                    attached: currentEndAttachment != nil,
                    fixedOther: baseEnds.start,
                    baseLine: line
                )
            }
        }
    }

    private func endpointKnob(
        isStart: Bool,
        point: CGPoint,
        attached: Bool,
        fixedOther: CGPoint,
        baseLine: SlideConnector
    ) -> some View {
        Circle()
            .fill(attached ? Color.green : Color.white)
            .overlay(
                Circle().strokeBorder(attached ? Color.white : Color.accentColor, lineWidth: 2)
            )
            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            .frame(width: 12, height: 12)
            .padding(6)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("slideCanvas"))
                    .onChanged { value in
                        let proposed = CGPoint(
                            x: (value.location.x / scale).clamped(-10_000...10_000),
                            y: (value.location.y / scale).clamped(-10_000...10_000)
                        )
                        let flags = NSEvent.modifierFlags
                        let magnetic = snapEnabled && !flags.contains(.option)
                        let constrainAngle = flags.contains(.shift)
                        let resolved = SlideConnector.snappedEndpoint(
                            from: fixedOther,
                            to: proposed,
                            among: allObjects,
                            excluding: object.id,
                            hidden: hiddenObjects,
                            magnetic: magnetic,
                            constrainAngle: constrainAngle
                        )
                        guard resolved.point != fixedOther else { return }
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            draggingStart = isStart
                            draftPoint = resolved.point
                            draftAttachment = resolved.attachment
                            let startPt = isStart ? resolved.point : fixedOther
                            let endPt = isStart ? fixedOther : resolved.point
                            let startLink = isStart ? resolved.attachment : baseLine.startAttachment
                            let endLink = isStart ? baseLine.endAttachment : resolved.attachment
                            preview(.connector(
                                id: object.id,
                                start: startPt,
                                end: endPt,
                                startAttachment: startLink,
                                endAttachment: endLink
                            ))
                        }
                    }
                    .onEnded { value in
                        let proposed = CGPoint(
                            x: (value.location.x / scale).clamped(-10_000...10_000),
                            y: (value.location.y / scale).clamped(-10_000...10_000)
                        )
                        let flags = NSEvent.modifierFlags
                        let magnetic = snapEnabled && !flags.contains(.option)
                        let constrainAngle = flags.contains(.shift)
                        let resolved = SlideConnector.snappedEndpoint(
                            from: fixedOther,
                            to: proposed,
                            among: allObjects,
                            excluding: object.id,
                            hidden: hiddenObjects,
                            magnetic: magnetic,
                            constrainAngle: constrainAngle
                        )
                        let finalPoint = resolved.point == fixedOther ? (draftPoint ?? point) : resolved.point
                        let finalAttachment = resolved.point == fixedOther ? draftAttachment : resolved.attachment
                        let startPt = isStart ? finalPoint : fixedOther
                        let endPt = isStart ? fixedOther : finalPoint
                        let startLink = isStart ? finalAttachment : baseLine.startAttachment
                        let endLink = isStart ? baseLine.endAttachment : finalAttachment
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            draggingStart = nil
                            draftPoint = nil
                            draftAttachment = nil
                            preview(nil)
                            if startPt != endPt {
                                commit(startPt, endPt, startLink, endLink)
                            }
                        }
                    }
            )
            .position(x: point.x * scale, y: point.y * scale)
            .help(isStart ? "拖动调整连接线起点（靠近形状边缘自动磁吸，按住 Shift 锁定 45° 方向，Option 临时关闭吸附）" :
                            "拖动调整连接线终点（靠近形状边缘自动磁吸，按住 Shift 锁定 45° 方向，Option 临时关闭吸附）")
            .accessibilityLabel(isStart ? "连接线起点控制点" : "连接线终点控制点")
    }
}

// MARK: - Table Direct Canvas Column/Row Divider Resizing & Multi-Cell Highlights

struct SlideTableCanvasOverlay: View {
    let object: SlideObject
    let table: SlideTable
    let selectedCells: Set<String>
    let scale: CGFloat
    let previewTracks: ([Double], [Double]) -> Void
    let clearPreview: () -> Void
    let commitTracks: (SlideTable) -> Void

    @State private var activeAxis: SlideTable.Axis?
    @State private var activeDivider: Int?
    @State private var draftTable: SlideTable?
    @State private var hoveredKey: String?

    var body: some View {
        let displayTable = draftTable ?? table
        let colEdges = SlideTable.edges(displayTable.columns, across: object.width)
        let rowEdges = SlideTable.edges(displayTable.rows, across: object.height)

        ZStack(alignment: .topLeading) {
            if selectedCells.count > 1 {
                ForEach(displayTable.cells.filter { selectedCells.contains($0.id) }) { cell in
                    if let rect = displayTable.cellFrame(for: cell.id, width: object.width, height: object.height) {
                        Rectangle()
                            .fill(Color.accentColor.opacity(0.14))
                            .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5))
                            .frame(width: rect.width * scale, height: rect.height * scale)
                            .position(
                                x: (object.x + Double(rect.midX)) * scale,
                                y: (object.y + Double(rect.midY)) * scale
                            )
                            .allowsHitTesting(false)
                    }
                }
            }

            if colEdges.count > 2 {
                ForEach(1..<(colEdges.count - 1), id: \.self) { divider in
                    let xPx = (object.x + colEdges[divider]) * scale
                    let key = "col-\(divider)"
                    let active = (activeAxis == .column && activeDivider == divider) || hoveredKey == key
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: 8, height: object.height * scale)
                        .overlay {
                            if active {
                                Rectangle()
                                    .fill(Color.accentColor)
                                    .frame(width: 2, height: object.height * scale)
                            }
                        }
                        .background(ResizeCursorView(horizontal: true))
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside { hoveredKey = key }
                            else if hoveredKey == key { hoveredKey = nil }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .named("slideCanvas"))
                                .onChanged { value in
                                    var updated = table
                                    updated.resizeDivider(.column, at: divider, delta: Double(value.translation.width / scale), totalLength: object.width)
                                    var tx = Transaction()
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        activeAxis = .column
                                        activeDivider = divider
                                        draftTable = updated
                                        previewTracks(updated.columns, updated.rows)
                                    }
                                }
                                .onEnded { value in
                                    var updated = table
                                    updated.resizeDivider(.column, at: divider, delta: Double(value.translation.width / scale), totalLength: object.width)
                                    var tx = Transaction()
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        activeAxis = nil
                                        activeDivider = nil
                                        draftTable = nil
                                        clearPreview()
                                        if updated != table { commitTracks(updated) }
                                    }
                                }
                        )
                        .position(x: xPx, y: (object.y + object.height / 2) * scale)
                        .help("左右拖动调整列宽")
                }
            }

            if rowEdges.count > 2 {
                ForEach(1..<(rowEdges.count - 1), id: \.self) { divider in
                    let yPx = (object.y + rowEdges[divider]) * scale
                    let key = "row-\(divider)"
                    let active = (activeAxis == .row && activeDivider == divider) || hoveredKey == key
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: object.width * scale, height: 8)
                        .overlay {
                            if active {
                                Rectangle()
                                    .fill(Color.accentColor)
                                    .frame(width: object.width * scale, height: 2)
                            }
                        }
                        .background(ResizeCursorView(horizontal: false))
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside { hoveredKey = key }
                            else if hoveredKey == key { hoveredKey = nil }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .named("slideCanvas"))
                                .onChanged { value in
                                    var updated = table
                                    updated.resizeDivider(.row, at: divider, delta: Double(value.translation.height / scale), totalLength: object.height)
                                    var tx = Transaction()
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        activeAxis = .row
                                        activeDivider = divider
                                        draftTable = updated
                                        previewTracks(updated.columns, updated.rows)
                                    }
                                }
                                .onEnded { value in
                                    var updated = table
                                    updated.resizeDivider(.row, at: divider, delta: Double(value.translation.height / scale), totalLength: object.height)
                                    var tx = Transaction()
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        activeAxis = nil
                                        activeDivider = nil
                                        draftTable = nil
                                        clearPreview()
                                        if updated != table { commitTracks(updated) }
                                    }
                                }
                        )
                        .position(x: (object.x + object.width / 2) * scale, y: yPx)
                        .help("上下拖动调整行高")
                }
            }
        }
    }
}

private struct ResizeCursorView: NSViewRepresentable {
    let horizontal: Bool

    final class CursorNSView: NSView {
        var horizontal = true
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: horizontal ? .resizeLeftRight : .resizeUpDown)
        }
    }

    func makeNSView(context: Context) -> CursorNSView {
        let view = CursorNSView()
        view.horizontal = horizontal
        return view
    }

    func updateNSView(_ nsView: CursorNSView, context: Context) {
        if nsView.horizontal != horizontal {
            nsView.horizontal = horizontal
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }
}

// MARK: - Shape Library & Preset Catalog

struct SlideShapeSpec: Identifiable, Equatable {
    let preset: String
    let title: String
    let defaultSize: CGSize

    var id: String { preset }
}

enum SlideShapeCatalog {
    static let all: [SlideShapeSpec] = [
        .init(preset: "rect", title: "矩形", defaultSize: CGSize(width: 220, height: 110)),
        .init(preset: "roundRect", title: "圆角矩形", defaultSize: CGSize(width: 220, height: 110)),
        .init(preset: "ellipse", title: "椭圆", defaultSize: CGSize(width: 180, height: 120)),
        .init(preset: "diamond", title: "菱形", defaultSize: CGSize(width: 180, height: 130)),
        .init(preset: "triangle", title: "三角形", defaultSize: CGSize(width: 170, height: 135)),
        .init(preset: "hexagon", title: "六边形", defaultSize: CGSize(width: 200, height: 120)),
        .init(preset: "chevron", title: "流程燕尾标", defaultSize: CGSize(width: 210, height: 96)),
        .init(preset: "rightArrow", title: "右箭头", defaultSize: CGSize(width: 210, height: 90)),
        .init(preset: "leftArrow", title: "左箭头", defaultSize: CGSize(width: 210, height: 90)),
        .init(preset: "upArrow", title: "上箭头", defaultSize: CGSize(width: 96, height: 170)),
        .init(preset: "downArrow", title: "下箭头", defaultSize: CGSize(width: 96, height: 170))
    ]

    static let themeStyles: [(title: String, fill: String, hollow: Bool, outline: ImportedBorder?)] = [
        ("靛蓝实心", Palette.indigo, false, nil),
        ("墨黑实心", Palette.ink, false, nil),
        ("砖红强调", "A34E42", false, nil),
        ("墨绿学术", "286B61", false, nil),
        ("淡蓝底框", "EDF2FC", false, ImportedBorder(color: Palette.indigo, width: 1.8)),
        ("靛蓝线框", Palette.indigo, true, ImportedBorder(color: Palette.indigo, width: 2.2)),
        ("墨黑线框", Palette.ink, true, ImportedBorder(color: Palette.ink, width: 1.8))
    ]

    static func title(for preset: String?) -> String {
        guard let preset, preset != "rect" else { return "矩形" }
        return all.first(where: { $0.preset == preset })?.title ?? "形状"
    }

    static func makeObject(
        preset: String,
        styleIndex: Int = 0,
        canvas: SlideCanvas = .widescreen
    ) -> SlideObject {
        let spec = all.first(where: { $0.preset == preset }) ?? all[0]
        let style = themeStyles.indices.contains(styleIndex) ? themeStyles[styleIndex] : themeStyles[0]
        let width = Double(spec.defaultSize.width)
        let height = Double(spec.defaultSize.height)
        return SlideObject(
            kind: .rectangle,
            x: max(24, (canvas.width - width) / 2),
            y: max(24, (canvas.height - height) / 2),
            width: width,
            height: height,
            color: style.fill,
            presetShape: spec.preset == "rect" ? nil : spec.preset,
            outline: style.outline,
            hollow: style.hollow ? true : nil
        )
    }
}

struct ShapePreviewIcon: Shape {
    let preset: String

    func path(in rect: CGRect) -> Path {
        // OfficeDrawing.path uses CoreGraphics bottom-left coordinates (minY = bottom, maxY = top).
        // Flip vertically in rect so top-left SwiftUI previews match slide rendering orientation.
        let cgPath = OfficeDrawing.path(preset == "rect" ? nil : preset, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        var transform = CGAffineTransform(translationX: rect.minX, y: rect.maxY).scaledBy(x: 1, y: -1)
        if let flipped = cgPath.copy(using: &transform) {
            return Path(flipped)
        }
        return Path(rect)
    }
}

struct ShapePickerPopover: View {
    let insertShape: (String, Int) -> Void
    let insertConnector: (SlideConnector.Arrow, SlideConnector.Arrow) -> Void
    var insertRoutedConnector: ((SlideConnector.Arrow, SlideConnector.Arrow, SlideConnector.Routing) -> Void)? = nil
    @AppStorage("preferredShapeStyleIndex") private var selectedStyle = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("插入形状与连接线").font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("预设配色样式").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(Array(SlideShapeCatalog.themeStyles.enumerated()), id: \.offset) { idx, style in
                        Button {
                            selectedStyle = idx
                        } label: {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(style.hollow ? Color.clear : Color(nsColor: Palette.color(style.fill)))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(
                                            Color(nsColor: Palette.color(style.outline?.color ?? style.fill)),
                                            lineWidth: style.hollow ? 2 : 1
                                        )
                                )
                                .frame(width: 24, height: 18)
                                .padding(2)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(selectedStyle == idx ? Color.accentColor : Color.clear, lineWidth: 2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(style.title)
                    }
                }
            }

            Divider()

            Text("基本形状与箭头").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 8), count: 4), spacing: 8) {
                ForEach(SlideShapeCatalog.all) { spec in
                    let style = SlideShapeCatalog.themeStyles.indices.contains(selectedStyle)
                        ? SlideShapeCatalog.themeStyles[selectedStyle]
                        : SlideShapeCatalog.themeStyles[0]
                    Button {
                        insertShape(spec.preset, selectedStyle)
                    } label: {
                        VStack(spacing: 4) {
                            ShapePreviewIcon(preset: spec.preset)
                                .fill(style.hollow ? Color.clear : Color(nsColor: Palette.color(style.fill)).opacity(0.88))
                                .overlay(
                                    ShapePreviewIcon(preset: spec.preset)
                                        .stroke(
                                            Color(nsColor: Palette.color(style.outline?.color ?? style.fill)),
                                            lineWidth: 1.6
                                        )
                                )
                                .frame(width: 32, height: 22)
                            Text(spec.title)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                        .frame(width: 62, height: 48)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("插入\(spec.title)（插入后可直接双击输入文字）")
                }
            }

            Divider()

            Text("连接线（支持吸附形状边缘）").font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button {
                        if let insertRoutedConnector { insertRoutedConnector(.none, .none, .straight) }
                        else { insertConnector(.none, .none) }
                    } label: {
                        Label("直线", systemImage: "line.diagonal")
                    }
                    Button {
                        if let insertRoutedConnector { insertRoutedConnector(.none, .triangle, .straight) }
                        else { insertConnector(.none, .triangle) }
                    } label: {
                        Label("单向箭头", systemImage: "arrow.up.right")
                    }
                    Button {
                        if let insertRoutedConnector { insertRoutedConnector(.triangle, .triangle, .straight) }
                        else { insertConnector(.triangle, .triangle) }
                    } label: {
                        Label("双向箭头", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                }
                if let insertRoutedConnector {
                    HStack(spacing: 8) {
                        Button {
                            insertRoutedConnector(.none, .triangle, .elbow)
                        } label: {
                            Label("正交折线箭头", systemImage: "arrow.turn.down.right")
                        }
                        Button {
                            insertRoutedConnector(.none, .triangle, .curved)
                        } label: {
                            Label("平滑曲线箭头", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        }
                    }
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 308)
    }
}

struct ShapeQuickFlowHandles: View {
    let object: SlideObject
    let scale: CGFloat
    let canvas: SlideCanvas
    let extend: (SlideConnector.Attachment.Edge) -> Void

    var body: some View {
        let angle = object.pictureAppearance?.angle ?? 0
        ZStack(alignment: .topLeading) {
            ForEach(SlideConnector.Attachment.Edge.allCases, id: \.rawValue) { edge in
                let anchor = edge.point(in: object.frame, angle: angle)
                let outward = edge.outwardVector
                let pos = CGPoint(
                    x: anchor.x * scale + outward.x * 20,
                    y: anchor.y * scale + outward.y * 20
                )
                if pos.x >= 8 && pos.x <= canvas.width * scale - 8 &&
                    pos.y >= 8 && pos.y <= canvas.height * scale - 8 {
                    Button {
                        extend(edge)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 18, height: 18)
                            .background(Color(nsColor: .windowBackgroundColor).opacity(0.96), in: Circle())
                            .overlay(Circle().strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.2))
                            .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                    }
                    .buttonStyle(.plain)
                    .position(x: pos.x, y: pos.y)
                    .help("向\(edge.directionTitle)一键衍生并连线新流程节点")
                    .accessibilityLabel("向\(edge.directionTitle)添加流程节点")
                }
            }
        }
    }
}

// MARK: - Trackpad Pinch-to-Zoom & Spacebar Hand-Pan

struct CanvasViewportMonitor: NSViewRepresentable {
    var onMagnify: (CGFloat) -> Void

    final class Coordinator {
        weak var view: NSView?
        var onMagnify: (CGFloat) -> Void
        var monitor: Any?

        init(onMagnify: @escaping (CGFloat) -> Void) {
            self.onMagnify = onMagnify
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onMagnify: onMagnify) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify]) { [weak coordinator] event in
            guard let coordinator,
                  let view = coordinator.view,
                  let window = view.window,
                  event.window === window,
                  window.attachedSheet == nil,
                  NSApp.modalWindow == nil else { return event }
            let local = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(local) else { return event }
            coordinator.onMagnify(event.magnification)
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onMagnify = onMagnify
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }
}

struct SpaceHandPanOverlay: NSViewRepresentable {
    var onFreePan: (CGSize) -> Void

    final class HandPanNSView: NSView {
        var onFreePan: ((CGSize) -> Void)?
        private var dragging = false
        private var lastScreenLocation: NSPoint = .zero

        override var acceptsFirstResponder: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: dragging ? .closedHand : .openHand)
        }

        private func findWorkspaceScrollView() -> NSScrollView? {
            enclosingScrollView
        }

        override func mouseDown(with event: NSEvent) {
            dragging = true
            lastScreenLocation = NSEvent.mouseLocation
            window?.invalidateCursorRects(for: self)
            NSCursor.closedHand.push()
        }

        override func mouseDragged(with event: NSEvent) {
            guard dragging else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - lastScreenLocation.x
            let dy = current.y - lastScreenLocation.y
            lastScreenLocation = current
            guard abs(dx) > 0.1 || abs(dy) > 0.1 else { return }

            if let scrollView = findWorkspaceScrollView() {
                let clip = scrollView.contentView
                var target = clip.bounds
                target.origin.x -= dx
                if clip.isFlipped {
                    target.origin.y += dy
                } else {
                    target.origin.y -= dy
                }
                let constrained = clip.constrainBoundsRect(target)
                clip.scroll(to: constrained.origin)
                scrollView.reflectScrolledClipView(clip)
            } else {
                // Screen coordinates have +Y upward; SwiftUI offset has +Y downward.
                onFreePan?(CGSize(width: dx, height: -dy))
            }
        }

        override func mouseUp(with event: NSEvent) {
            if dragging {
                dragging = false
                NSCursor.pop()
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    func makeNSView(context: Context) -> HandPanNSView {
        let view = HandPanNSView()
        view.onFreePan = onFreePan
        return view
    }

    func updateNSView(_ nsView: HandPanNSView, context: Context) {
        nsView.onFreePan = onFreePan
    }
}

private extension CGFloat {
    func clamped(_ range: ClosedRange<CGFloat>) -> CGFloat {
        isFinite ? Swift.min(range.upperBound, Swift.max(range.lowerBound, self)) : range.lowerBound
    }
}
