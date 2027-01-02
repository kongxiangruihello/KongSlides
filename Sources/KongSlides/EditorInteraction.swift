import AppKit
import SwiftUI

struct EditorKeyMonitor: NSViewRepresentable {
    var handle: (NSEvent) -> Bool
    var flagsChanged: (NSEvent) -> Void = { _ in }
    var spaceChanged: (Bool) -> Void = { _ in }

    final class Coordinator {
        weak var view: NSView?
        var handle: (NSEvent) -> Bool
        var flagsChanged: (NSEvent) -> Void = { _ in }
        var spaceChanged: (Bool) -> Void = { _ in }
        var spaceHeld = false
        var monitor: Any?

        init(handle: @escaping (NSEvent) -> Bool) { self.handle = handle }

        func releaseSpaceIfNeeded() {
            if spaceHeld {
                spaceHeld = false
                spaceChanged(false)
            }
        }

        func stop() {
            releaseSpaceIfNeeded()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(handle: handle) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.flagsChanged = flagsChanged
        coordinator.spaceChanged = spaceChanged
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak coordinator] event in
            guard let coordinator, let window = coordinator.view?.window, event.window === window else { return event }
            if event.type == .keyUp && event.keyCode == 49 {
                if coordinator.spaceHeld {
                    coordinator.releaseSpaceIfNeeded()
                    return nil
                }
                return event
            }
            guard window.attachedSheet == nil, NSApp.modalWindow == nil else {
                coordinator.releaseSpaceIfNeeded()
                return event
            }
            if event.type == .flagsChanged { coordinator.flagsChanged(event); return event }
            if window.firstResponder is NSTextView {
                coordinator.releaseSpaceIfNeeded()
                return event
            }
            if event.type == .keyDown && event.keyCode == 49 {
                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                if modifiers.isEmpty {
                    if !coordinator.spaceHeld {
                        coordinator.spaceHeld = true
                        coordinator.spaceChanged(true)
                    }
                    return nil
                }
            }
            guard event.type == .keyDown, coordinator.handle(event) else { return event }
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.handle = handle
        context.coordinator.flagsChanged = flagsChanged
        context.coordinator.spaceChanged = spaceChanged
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.stop() }
}

struct SlideResizeHandles: View {
    let frame: CGRect
    var angle: Double = 0
    let scale: CGFloat
    let proportional: Bool
    var canRotate: Bool = false
    var autoFit: (() -> Void)? = nil
    var snapResize: ((ResizeHandle, CGRect, Bool, Bool) -> CGRect)? = nil
    var previewResize: ((CGRect?) -> Void)? = nil
    var previewRotate: ((Double?) -> Void)? = nil
    var commitRotate: ((Double) -> Void)? = nil
    let commit: (CGRect) -> Void
    @State private var preview: CGRect?
    @State private var draftAngle: Double?

    private static func rotated(_ point: CGPoint, around center: CGPoint, degrees: Double) -> CGPoint {
        guard degrees != 0 else { return point }
        let rad = CGFloat(degrees * .pi / 180)
        let dx = point.x - center.x
        let dy = point.y - center.y
        return CGPoint(
            x: center.x + dx * cos(rad) - dy * sin(rad),
            y: center.y + dx * sin(rad) + dy * cos(rad)
        )
    }

    var body: some View {
        let outline = preview ?? frame
        let activeAngle = draftAngle ?? angle
        let center = CGPoint(x: outline.midX, y: outline.midY)
        let handles = ResizeHandle.active(proportional: proportional)
        ZStack(alignment: .topLeading) {
            if preview != nil || draftAngle != nil || activeAngle != 0 {
                Path { path in
                    let corners = [
                        CGPoint(x: outline.minX, y: outline.minY),
                        CGPoint(x: outline.maxX, y: outline.minY),
                        CGPoint(x: outline.maxX, y: outline.maxY),
                        CGPoint(x: outline.minX, y: outline.maxY)
                    ].map { pt -> CGPoint in
                        let r = Self.rotated(pt, around: center, degrees: activeAngle)
                        return CGPoint(x: r.x * scale, y: r.y * scale)
                    }
                    if let first = corners.first {
                        path.move(to: first)
                        for pt in corners.dropFirst() { path.addLine(to: pt) }
                        path.closeSubpath()
                    }
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.8, dash: preview != nil && previewResize == nil ? [5, 3] : []))
                .allowsHitTesting(false)
            }
            if canRotate {
                let topMid = Self.rotated(CGPoint(x: outline.midX, y: outline.minY), around: center, degrees: activeAngle)
                let rad = CGFloat(activeAngle * .pi / 180)
                let nx = sin(rad)
                let ny = -cos(rad)
                let startPx = CGPoint(x: topMid.x * scale, y: topMid.y * scale)
                let knobPx = CGPoint(x: startPx.x + nx * 24, y: startPx.y + ny * 24)
                Path { path in
                    path.move(to: startPx)
                    path.addLine(to: knobPx)
                }
                .stroke(Color.accentColor, lineWidth: 1.5)
                .allowsHitTesting(false)

                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.5))
                    .overlay(
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                    )
                    .frame(width: 16, height: 16)
                    .padding(5)
                    .contentShape(Circle())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("slideCanvas"))
                            .onChanged { value in
                                let centerPx = CGPoint(x: center.x * scale, y: center.y * scale)
                                let snapped = CanvasRotation.angle(
                                    center: centerPx,
                                    start: value.startLocation,
                                    current: value.location,
                                    initial: angle,
                                    snapFifteenDegrees: NSEvent.modifierFlags.contains(.shift)
                                )
                                var tx = Transaction()
                                tx.disablesAnimations = true
                                withTransaction(tx) {
                                    draftAngle = snapped
                                    previewRotate?(snapped)
                                }
                            }
                            .onEnded { value in
                                let centerPx = CGPoint(x: center.x * scale, y: center.y * scale)
                                let finalAngle = CanvasRotation.angle(
                                    center: centerPx,
                                    start: value.startLocation,
                                    current: value.location,
                                    initial: angle,
                                    snapFifteenDegrees: NSEvent.modifierFlags.contains(.shift)
                                )
                                var tx = Transaction()
                                tx.disablesAnimations = true
                                withTransaction(tx) {
                                    draftAngle = nil
                                    previewRotate?(nil)
                                    commitRotate?(finalAngle)
                                }
                            }
                    )
                    .position(knobPx)
                    .help("拖动旋转对象（按住 Shift 按 15° 吸附）")
                    .accessibilityLabel("旋转控制柄")

                if let liveAngle = draftAngle {
                    Text("\(liveAngle.formatted(.number.precision(.fractionLength(0...1))))°")
                        .font(.caption2.monospacedDigit().bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule())
                        .position(x: knobPx.x + nx * 20, y: knobPx.y + ny * 20)
                        .allowsHitTesting(false)
                }
            }
            ForEach(handles, id: \.self) { handle in
                let rawPos = handle.position(in: outline)
                let pos = Self.rotated(rawPos, around: center, degrees: activeAngle)
                let width: CGFloat = handle.isVerticalEdge ? 13 : (handle.isHorizontalEdge ? 7 : 9)
                let height: CGFloat = handle.isHorizontalEdge ? 13 : (handle.isVerticalEdge ? 7 : 9)
                RoundedRectangle(cornerRadius: (handle.isVerticalEdge || handle.isHorizontalEdge) ? 2 : 1)
                    .fill(.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: (handle.isVerticalEdge || handle.isHorizontalEdge) ? 2 : 1)
                            .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    )
                    .frame(width: width, height: height)
                    .rotationEffect(.degrees(activeAngle))
                    .padding(4)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if handle.isVerticalEdge { autoFit?() }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("slideCanvas"))
                        .onChanged { value in
                            let updated = newFrame(handle, value.translation)
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                preview = updated
                                previewResize?(updated)
                            }
                        }
                        .onEnded { value in
                            let updated = newFrame(handle, value.translation)
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                preview = nil
                                previewResize?(nil)
                                commit(updated)
                            }
                        })
                    .position(x: pos.x * scale, y: pos.y * scale)
                    .help(handle.isVerticalEdge && autoFit != nil ? "拖动调整高度，双击自适应文字高度（按住 Option 中心缩放）" :
                          (handle.isHorizontalEdge ? "拖动调整宽度并自动换行（按住 Option 中心缩放）" : "拖动调整尺寸（按住 Shift 锁定比例，Option 中心缩放）"))
                    .accessibilityHidden(true)
            }
            if let liveFrame = preview {
                Text("\(Int(liveFrame.width.rounded())) × \(Int(liveFrame.height.rounded()))")
                    .font(.caption2.monospacedDigit().bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: Capsule())
                    .position(x: liveFrame.midX * scale, y: min(scale * 1060, liveFrame.maxY * scale + 16))
                    .allowsHitTesting(false)
            }
        }
    }

    private func newFrame(_ handle: ResizeHandle, _ delta: CGSize) -> CGRect {
        let flags = NSEvent.modifierFlags
        let lockAspect = proportional || flags.contains(.shift)
        let centered = flags.contains(.option)
        var unrotatedDelta = CGSize(width: delta.width / scale, height: delta.height / scale)
        if angle != 0 {
            let rad = CGFloat(-angle * .pi / 180)
            let dx = unrotatedDelta.width
            let dy = unrotatedDelta.height
            unrotatedDelta = CGSize(
                width: dx * cos(rad) - dy * sin(rad),
                height: dx * sin(rad) + dy * cos(rad)
            )
        }
        let raw = handle.resized(frame, translation: unrotatedDelta, proportional: lockAspect, fromCenter: centered)
        if angle == 0, let snapResize {
            return snapResize(handle, raw, lockAspect, centered)
        }
        return raw
    }
}

struct NotesFocusView: View {
    @Binding var document: SlidesDocument
    @Binding var slideID: UUID?
    @Binding var fontSize: Double
    @Environment(\.dismiss) private var dismiss
    @State private var continuous = false

    private var index: Int { document.deck.slides.firstIndex { $0.id == slideID } ?? 0 }
    private var slide: Slide { document.deck.slides[index] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text("逐字讲稿").font(.headline)
                Button("上一页") { go(-1) }.disabled(index == 0 || continuous)
                Button("下一页") { go(1) }.disabled(index + 1 >= document.deck.slides.count || continuous)
                Text("\(index + 1) / \(document.deck.slides.count)").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Toggle("连续阅读", isOn: $continuous)
                Stepper("\(Int(fontSize)) 磅", value: $fontSize, in: 12...36)
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if continuous {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(Array(document.deck.slides.enumerated()), id: \.element.id) { offset, row in
                                VStack(alignment: .leading, spacing: 8) {
                                    Button("第 \(offset + 1) 页 · \(row.title)") {
                                        slideID = row.id
                                        continuous = false
                                    }.font(.headline).buttonStyle(.link)
                                    Text(row.speakerNotes.isEmpty ? "本页暂无讲稿" : row.speakerNotes)
                                        .font(.system(size: fontSize)).textSelection(.enabled)
                                    Divider()
                                }.id(row.id)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.onAppear { scroll.scrollTo(slide.id, anchor: .top) }
                }
            } else {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading) {
                        SlideSurface(slide: slide, images: document.deck.images, canvas: document.deck.pageCanvas)
                        Text(slide.title).font(.headline)
                        Text(slide.section).foregroundStyle(.secondary)
                    }.frame(width: 250)
                    TextEditor(text: notesBinding(for: slide.id))
                        .font(.system(size: fontSize)).id(slide.id)
                        .accessibilityLabel("本页逐字讲稿")
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .padding(18)
        .frame(minWidth: 820, minHeight: 560)
    }

    private func notesBinding(for id: UUID) -> Binding<String> {
        Binding(get: { document.deck.slides.first { $0.id == id }?.speakerNotes ?? "" },
                set: { text in
                    if let position = document.deck.slides.firstIndex(where: { $0.id == id }) {
                        document.deck.slides[position].speakerNotes = text
                    }
                })
    }

    private func go(_ delta: Int) {
        let next = index + delta
        if document.deck.slides.indices.contains(next) { slideID = document.deck.slides[next].id }
    }
}

extension SlideObject.Kind {
    var inspectorTitle: String {
        switch self {
        case .text: "文字与段落"
        case .image: "图片与裁剪"
        case .rectangle: "形状属性"
        case .table: "表格属性"
        case .connector: "连接线属性"
        }
    }
}
