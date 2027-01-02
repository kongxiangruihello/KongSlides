import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Axis Constraint & Smart Step-and-Repeat Memory

enum CanvasDragConstraint {
    static func constrain(_ rawDelta: CGSize, axisLocked: Bool) -> CGSize {
        guard axisLocked else { return rawDelta }
        if abs(rawDelta.width) >= abs(rawDelta.height) {
            return CGSize(width: rawDelta.width, height: 0)
        }
        return CGSize(width: 0, height: rawDelta.height)
    }
}

struct SmartDuplicateMemory: Equatable {
    var slideID: UUID
    var lastPastedIDs: Set<UUID>
    var step: CGSize
    var pendingCustomStep: Bool = false

    static let defaultStep = CGSize(width: 18, height: 18)

    static func nextOffset(
        memory: SmartDuplicateMemory?,
        currentSlideID: UUID,
        selectedIDs: Set<UUID>
    ) -> CGSize {
        guard let memory,
              memory.slideID == currentSlideID,
              !selectedIDs.isEmpty,
              memory.lastPastedIDs == selectedIDs else {
            return defaultStep
        }
        return memory.step
    }

    mutating func recordMove(on currentSlideID: UUID, movedIDs: Set<UUID>, delta: CGSize) {
        guard slideID == currentSlideID,
              pendingCustomStep,
              !movedIDs.isEmpty,
              lastPastedIDs == movedIDs else { return }
        step = CGSize(width: step.width + delta.width, height: step.height + delta.height)
    }
}

// MARK: - Live Duplicate Drag Preview & Multi-Object Bounding-Box Resize

enum MultiObjectResizePlanner {
    static func unionFrame(for ids: Set<UUID>, in objects: [SlideObject]) -> CGRect? {
        let unlocked = objects.filter { ids.contains($0.id) && !$0.isLocked }
        guard unlocked.count >= 2 else { return nil }
        let nonConnectors = unlocked.filter { $0.kind != .connector }
        let targets = nonConnectors.isEmpty ? unlocked : nonConnectors
        let combined = targets.reduce(CGRect.null) { $0.union($1.frame) }
        guard !combined.isNull, combined.width >= 1, combined.height >= 1 else { return nil }
        return combined
    }

    static func scaledSnapshots(
        for ids: Set<UUID>,
        in objects: [SlideObject],
        from initialBounds: CGRect,
        to targetBounds: CGRect,
        scaleFonts: Bool
    ) -> [UUID: MultiObjectResizeSnapshot] {
        guard initialBounds.width >= 1, initialBounds.height >= 1 else { return [:] }
        let sx = Double(targetBounds.width / initialBounds.width)
        let sy = Double(targetBounds.height / initialBounds.height)
        let fontRatio = scaleFonts ? sqrt(max(0.05, sx * sy)) : 1.0
        var result: [UUID: MultiObjectResizeSnapshot] = [:]

        for object in objects where ids.contains(object.id) && !object.isLocked {
            if object.kind == .connector, let line = object.connector {
                let startInSet = line.startAttachment.map { ids.contains($0.objectID) } ?? false
                let endInSet = line.endAttachment.map { ids.contains($0.objectID) } ?? false
                if startInSet || endInSet {
                    continue
                }
            }
            let relX = (object.x - Double(initialBounds.minX)) / Double(initialBounds.width)
            let relY = (object.y - Double(initialBounds.minY)) / Double(initialBounds.height)
            let newX = Double(targetBounds.minX) + relX * Double(targetBounds.width)
            let newY = Double(targetBounds.minY) + relY * Double(targetBounds.height)
            let minDim: Double = object.kind == .connector ? 1 : 12
            let newW = max(minDim, object.width * sx)
            let newH = max(minDim, object.height * sy)
            result[object.id] = MultiObjectResizeSnapshot(
                frame: CGRect(x: newX, y: newY, width: newW, height: newH),
                fontScale: fontRatio
            )
        }
        return result
    }
}

extension Slide {
    private static func previewDuplicateUUID(for source: UUID) -> UUID {
        var bytes = source.uuid
        bytes.0 ^= 0xD0
        bytes.1 ^= 0x91
        bytes.8 ^= 0x5A
        bytes.15 ^= 0xC3
        return UUID(uuid: bytes)
    }

    mutating func applyDuplicateDragPreview(movingIDs: Set<UUID>, delta: CGSize) {
        let dx = Double(delta.width)
        let dy = Double(delta.height)
        let sources = objects.filter { movingIDs.contains($0.id) && !$0.isLocked }
        guard !sources.isEmpty else { return }
        let idMap = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, Self.previewDuplicateUUID(for: $0.id)) })
        var groupMap: [UUID: UUID] = [:]
        var clones: [SlideObject] = []
        clones.reserveCapacity(sources.count)

        for item in sources {
            var copy = item
            copy.id = idMap[item.id] ?? Self.previewDuplicateUUID(for: item.id)
            copy.x = min(10_000, max(-10_000, copy.x + dx))
            copy.y = min(10_000, max(-10_000, copy.y + dy))
            if let g = item.groupID {
                let mapped = groupMap[g] ?? Self.previewDuplicateUUID(for: g)
                groupMap[g] = mapped
                copy.groupID = mapped
            }
            if var line = copy.connector {
                if let start = line.startAttachment {
                    line.startAttachment = idMap[start.objectID].map { .init(objectID: $0, edge: start.edge) }
                }
                if let end = line.endAttachment {
                    line.endAttachment = idMap[end.objectID].map { .init(objectID: $0, edge: end.edge) }
                }
                copy.connector = line
            }
            clones.append(copy)
        }
        objects.append(contentsOf: clones)
        resolveConnectorAttachments()
    }
}

// MARK: - Direct Canvas Image Drop & In-Place Replacement

struct LoadedCanvasImage: Equatable {
    let data: Data
    let pixelSize: CGSize
    let name: String
}

enum CanvasImageDropPlanner {
    static let deckExtensions: Set<String> = ["kongslides", "pptx", "ppt"]

    static func isDeckFileURL(_ url: URL) -> Bool {
        url.isFileURL && deckExtensions.contains(url.pathExtension.lowercased())
    }

    static func isImageFileURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty, let utType = UTType(filenameExtension: ext) else { return false }
        return utType.conforms(to: .image)
    }

    static func loadImages(from urls: [URL]) -> [LoadedCanvasImage] {
        var loaded: [LoadedCanvasImage] = []
        for url in urls where isImageFileURL(url) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = PhotoStorage.thumbnail(source),
                  let png = PhotoStorage.png(cgImage) else { continue }
            loaded.append(LoadedCanvasImage(
                data: png,
                pixelSize: CGSize(width: cgImage.width, height: cgImage.height),
                name: url.deletingPathExtension().lastPathComponent
            ))
        }
        return loaded
    }

    static func aspectFittedSize(_ pixelSize: CGSize, maxWidth: Double, maxHeight: Double, allowUpscale: Bool = false) -> CGSize {
        let w = max(1.0, Double(pixelSize.width))
        let h = max(1.0, Double(pixelSize.height))
        let rawScale = min(max(12.0, maxWidth) / w, max(12.0, maxHeight) / h)
        let scale = allowUpscale ? rawScale : min(1.0, rawScale)
        return CGSize(width: max(12.0, w * scale), height: max(12.0, h * scale))
    }
}

extension Deck {
    @discardableResult
    mutating func dropCanvasImages(
        _ incoming: [LoadedCanvasImage],
        onto slideIndex: Int,
        at canvasPoint: CGPoint,
        allowInPlaceReplace: Bool = true
    ) -> [UUID] {
        guard slides.indices.contains(slideIndex), !incoming.isEmpty else { return [] }
        let canvas = pageCanvas

        // Single image dropped onto an existing unlocked image object replaces it in-place.
        if incoming.count == 1, allowInPlaceReplace, let item = incoming.first {
            if let hitIdx = slides[slideIndex].objects.indices.reversed().first(where: { idx in
                let obj = slides[slideIndex].objects[idx]
                return obj.kind == .image && obj.movie == nil && !obj.isLocked && obj.frame.contains(canvasPoint)
            }) {
                let assetID = UUID()
                images[assetID] = item.data
                var target = slides[slideIndex].objects[hitIdx]
                target.imageID = assetID
                if target.pictureCrop != nil {
                    target.pictureCrop = PictureCrop.filling(image: item.pixelSize, frame: target.frame.size)
                } else {
                    let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
                    let fitted = CanvasImageDropPlanner.aspectFittedSize(
                        item.pixelSize,
                        maxWidth: target.width,
                        maxHeight: target.height,
                        allowUpscale: true
                    )
                    target.width = Double(fitted.width)
                    target.height = Double(fitted.height)
                    target.x = min(canvas.width - target.width, max(0, Double(center.x) - target.width / 2))
                    target.y = min(canvas.height - target.height, max(0, Double(center.y) - target.height / 2))
                }
                slides[slideIndex].objects[hitIdx] = target
                slides[slideIndex].resolveConnectorAttachments()
                return [target.id]
            }
        }

        if incoming.count == 1, let item = incoming.first {
            let fitted = CanvasImageDropPlanner.aspectFittedSize(
                item.pixelSize,
                maxWidth: canvas.width * 0.58,
                maxHeight: canvas.height * 0.58
            )
            let w = Double(fitted.width)
            let h = Double(fitted.height)
            let margin = 16.0
            let clampedX = min(max(margin, canvas.width - w - margin), max(margin, Double(canvasPoint.x) - w / 2))
            let clampedY = min(max(margin, canvas.height - h - margin), max(margin, Double(canvasPoint.y) - h / 2))
            let assetID = UUID()
            images[assetID] = item.data
            var obj = SlideObject(kind: .image, x: clampedX, y: clampedY, width: w, height: h, imageID: assetID)
            if !item.name.isEmpty { obj.objectName = item.name }
            slides[slideIndex].objects.append(obj)
            return [obj.id]
        }

        // Multi-image balanced grid centered around canvasPoint
        let count = incoming.count
        let cols = max(1, Int(ceil(sqrt(Double(count)))))
        let rows = max(1, Int(ceil(Double(count) / Double(cols))))
        let gutter = 16.0
        let outerMargin = 24.0
        let regionW = min(canvas.width - outerMargin * 2, Double(cols) * 280 + Double(cols - 1) * gutter)
        let regionH = min(canvas.height - outerMargin * 2, Double(rows) * 190 + Double(rows - 1) * gutter)
        let cellW = max(40, (regionW - Double(cols - 1) * gutter) / Double(cols))
        let cellH = max(40, (regionH - Double(rows - 1) * gutter) / Double(rows))
        let originX = min(max(outerMargin, canvas.width - regionW - outerMargin), max(outerMargin, Double(canvasPoint.x) - regionW / 2))
        let originY = min(max(outerMargin, canvas.height - regionH - outerMargin), max(outerMargin, Double(canvasPoint.y) - regionH / 2))

        var insertedIDs: [UUID] = []
        insertedIDs.reserveCapacity(count)
        for (offset, item) in incoming.enumerated() {
            let r = offset / cols
            let c = offset % cols
            let cellMinX = originX + Double(c) * (cellW + gutter)
            let cellMinY = originY + Double(r) * (cellH + gutter)
            let fitted = CanvasImageDropPlanner.aspectFittedSize(item.pixelSize, maxWidth: cellW, maxHeight: cellH)
            let w = Double(fitted.width)
            let h = Double(fitted.height)
            let x = cellMinX + (cellW - w) / 2
            let y = cellMinY + (cellH - h) / 2
            let assetID = UUID()
            images[assetID] = item.data
            var obj = SlideObject(kind: .image, x: x, y: y, width: w, height: h, imageID: assetID)
            if !item.name.isEmpty { obj.objectName = item.name }
            slides[slideIndex].objects.append(obj)
            insertedIDs.append(obj.id)
        }
        return insertedIDs
    }
}

// MARK: - Rich-Text Paragraph Split, Multi-TextBox Merge, Focus Cycling & Locking

extension Slide {
    private static func nonEmptyParagraphRanges(of object: SlideObject) -> [Range<Int>] {
        let ns = object.text as NSString
        return object.paragraphLineRanges().compactMap { entry -> Range<Int>? in
            guard entry.range.upperBound <= ns.length else { return nil }
            let slice = ns.substring(with: NSRange(location: entry.range.lowerBound, length: entry.range.count))
            guard !slice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return entry.range
        }
    }

    func canSplitTextBoxByParagraphs(_ id: UUID) -> Bool {
        guard let object = objects.first(where: { $0.id == id }),
              object.kind == .text,
              !object.isLocked else { return false }
        return Self.nonEmptyParagraphRanges(of: object).count >= 2
    }

    @discardableResult
    mutating func splitTextBoxByParagraphs(_ id: UUID, canvas: SlideCanvas, gap: Double = 12) -> [UUID] {
        guard let pos = objects.firstIndex(where: { $0.id == id }) else { return [] }
        let source = objects[pos]
        guard source.kind == .text, !source.isLocked else { return [] }
        let ranges = Self.nonEmptyParagraphRanges(of: source)
        guard ranges.count >= 2 else { return [] }

        var splitBoxes: [SlideObject] = []
        splitBoxes.reserveCapacity(ranges.count)
        var cursorY = source.y

        for range in ranges {
            let fragment = source.extractRichFragment(in: range)
            var box = SlideObject(
                kind: .text,
                x: source.x,
                y: min(max(0, canvas.height - 28), cursorY),
                width: source.width,
                height: 36,
                text: "",
                fontSize: source.fontSize,
                bold: source.bold,
                color: source.color,
                textLayout: source.textLayout,
                pictureAppearance: source.pictureAppearance,
                groupID: source.groupID
            )
            box.insertingRichFragment(fragment, replacing: 0..<0)
            let fitted = SlideText.fittedHeight(for: box)
            box.height = max(28, fitted)
            cursorY += box.height + gap
            splitBoxes.append(box)
        }

        objects.remove(at: pos)
        objects.insert(contentsOf: splitBoxes, at: pos)
        resolveConnectorAttachments()
        return splitBoxes.map(\.id)
    }

    func canMergeTextBoxes(_ ids: Set<UUID>) -> Bool {
        objects.filter { ids.contains($0.id) && !$0.isLocked && $0.kind == .text }.count >= 2
    }

    @discardableResult
    mutating func mergeTextBoxes(_ ids: Set<UUID>, canvas: SlideCanvas) -> UUID? {
        let candidates = objects.filter { ids.contains($0.id) && !$0.isLocked && $0.kind == .text }
        guard candidates.count >= 2 else { return nil }
        let sorted = candidates.sorted { a, b in
            if abs(a.y - b.y) > 16 { return a.y < b.y }
            return a.x < b.x
        }
        guard var merged = sorted.first,
              let hostIndex = objects.firstIndex(where: { $0.id == merged.id }) else { return nil }

        let minX = candidates.map(\.x).min() ?? merged.x
        let maxX = candidates.map { $0.x + $0.width }.max() ?? (merged.x + merged.width)
        merged.x = minX
        merged.y = sorted[0].y
        merged.width = max(120, maxX - minX)

        // Rebuild merged text losslessly from all non-empty boxes in reading order.
        let fragments: [RichTextClipboardFragment] = sorted.compactMap { box in
            guard !box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return box.extractRichFragment(in: 0..<box.text.utf16.count)
        }
        merged.replaceText(with: "")
        for (idx, fragment) in fragments.enumerated() {
            if idx > 0 {
                let end = merged.text.utf16.count
                merged.insertingRichFragment(
                    RichTextClipboardFragment(text: "\n", runs: [], paragraphs: [.init(), fragment.paragraphs.first ?? .init()]),
                    replacing: end..<end
                )
            }
            let end = merged.text.utf16.count
            merged.insertingRichFragment(fragment, replacing: end..<end)
        }
        let fitted = SlideText.fittedHeight(for: merged)
        let maxAllowed = max(merged.height, min(1080, canvas.height - max(0, merged.y) - 12))
        merged.height = max(32, min(maxAllowed, fitted))

        let absorbedIDs = Set(sorted.dropFirst().map(\.id))
        objects[hostIndex] = merged
        objects.removeAll { absorbedIDs.contains($0.id) }
        resolveConnectorAttachments()
        return merged.id
    }

    func nextFocusableObjectID(after current: UUID?, forward: Bool, excluding hidden: Set<UUID> = []) -> UUID? {
        let unlocked = objects
            .filter { !$0.isLocked && !hidden.contains($0.id) && $0.isCourseFooter != true }
            .sorted { a, b in
                if abs(a.y - b.y) > 16 { return a.y < b.y }
                return a.x < b.x
            }
        guard !unlocked.isEmpty else { return nil }
        guard let current, let idx = unlocked.firstIndex(where: { $0.id == current }) else {
            return forward ? unlocked.first?.id : unlocked.last?.id
        }
        let step = forward ? 1 : -1
        let nextIndex = (idx + step + unlocked.count) % unlocked.count
        return unlocked[nextIndex].id
    }

    @discardableResult
    mutating func setObjectsLocked(_ ids: Set<UUID>, locked: Bool) -> [UUID] {
        var affected: [UUID] = []
        for idx in objects.indices where ids.contains(objects[idx].id) {
            let nextValue: Bool? = locked ? true : nil
            if objects[idx].locked != nextValue {
                objects[idx].locked = nextValue
                affected.append(objects[idx].id)
            }
        }
        return affected
    }

    func lockedObjectID(at point: CGPoint, excluding hidden: Set<UUID> = []) -> UUID? {
        objects.reversed().first(where: { $0.isLocked && !hidden.contains($0.id) && $0.frame.contains(point) })?.id
    }

    @discardableResult
    mutating func unlockAllObjects() -> [UUID] {
        var unlocked: [UUID] = []
        for idx in objects.indices where objects[idx].isLocked {
            objects[idx].locked = nil
            unlocked.append(objects[idx].id)
        }
        return unlocked
    }
}

// MARK: - Floating Multi-Selection Quick Action Bar & Live Drag Coordinate Badge

struct CanvasMultiSelectToolbar: View {
    static let estimatedSize = CGSize(width: 392, height: 34)

    static func placement(
        for selectionFrame: CGRect,
        scale: CGFloat,
        canvasSize: CGSize,
        toolbarSize: CGSize = estimatedSize
    ) -> CGPoint {
        let halfW = toolbarSize.width / 2
        let halfH = toolbarSize.height / 2
        let minX = min(canvasSize.width / 2, 8 + halfW)
        let maxX = max(minX, canvasSize.width - 8 - halfW)
        let clampedX = min(maxX, max(minX, selectionFrame.midX * scale))

        let aboveY = selectionFrame.minY * scale - 12 - halfH
        let minY = min(canvasSize.height / 2, 8 + halfH)
        let maxY = max(minY, canvasSize.height - 8 - halfH)
        let chosenY: CGFloat
        if aboveY - halfH >= 6 {
            chosenY = aboveY
        } else {
            chosenY = min(maxY, selectionFrame.maxY * scale + 14 + halfH)
        }
        return CGPoint(x: clampedX, y: min(maxY, max(minY, chosenY)))
    }

    let selectedCount: Int
    let isSingleGroup: Bool
    let canMergeTexts: Bool
    let align: (ObjectAlignment) -> Void
    let distribute: (Bool) -> Void
    let matchSize: (ObjectSizeMatch) -> Void
    let mergeTexts: () -> Void
    let toggleGroup: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            iconButton("左对齐", icon: "align.horizontal.left") { align(.left) }
            iconButton("水平居中", icon: "align.horizontal.center") { align(.center) }
            iconButton("右对齐", icon: "align.horizontal.right") { align(.right) }
            iconButton("顶端对齐", icon: "align.vertical.top") { align(.top) }
            iconButton("垂直居中", icon: "align.vertical.center") { align(.middle) }
            iconButton("底端对齐", icon: "align.vertical.bottom") { align(.bottom) }

            if selectedCount >= 3 {
                barDivider
                Button { distribute(true) } label: {
                    Text("横均").font(.caption2.weight(.medium)).padding(.horizontal, 4).frame(height: 24)
                }
                .buttonStyle(.plain)
                .help("水平等距分布")
                Button { distribute(false) } label: {
                    Text("纵均").font(.caption2.weight(.medium)).padding(.horizontal, 4).frame(height: 24)
                }
                .buttonStyle(.plain)
                .help("垂直等距分布")
            }

            barDivider

            Menu {
                ForEach(ObjectSizeMatch.allCases, id: \.self) { match in
                    Button(match.title) { matchSize(match) }
                }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("统一尺寸（等宽 / 等高 / 等宽等高）")

            if canMergeTexts {
                barDivider
                Button(action: mergeTexts) {
                    Label("合并文本", systemImage: "text.append")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .frame(height: 24)
                }
                .buttonStyle(.plain)
                .help("按从上到下阅读顺序合并所选文本框")
            }

            barDivider

            Button(action: toggleGroup) {
                Label(isSingleGroup ? "解散" : "组合", systemImage: isSingleGroup ? "square.grid.2x2" : "square.on.square")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
            }
            .buttonStyle(.plain)
            .help(isSingleGroup ? "解散组合（⌥⌘G）" : "组合所选对象（⌥⌘G）")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("多选快捷排版栏")
    }

    private var barDivider: some View {
        Divider().frame(height: 16).padding(.horizontal, 2)
    }

    private func iconButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

struct CanvasDragCoordinateBadge: View {
    let movedFrame: CGRect
    let duplicating: Bool
    let scale: CGFloat
    let canvasHeight: CGFloat

    var body: some View {
        let prefix = duplicating ? "复制 · " : ""
        let xText = Int(movedFrame.minX.rounded())
        let yText = Int(movedFrame.minY.rounded())
        Text("\(prefix)\(xText), \(yText)")
            .font(.caption2.monospacedDigit().bold())
            .foregroundStyle(duplicating ? Color.accentColor : .primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(.regularMaterial, in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    duplicating ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.2),
                    lineWidth: 1
                )
            )
            .position(
                x: movedFrame.midX * scale,
                y: min(canvasHeight * scale - 14, movedFrame.maxY * scale + 16)
            )
            .allowsHitTesting(false)
    }
}
