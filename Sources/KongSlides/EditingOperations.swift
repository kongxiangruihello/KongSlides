import Foundation

struct PictureCrop: Codable, Equatable {
    var left = 0.0
    var top = 0.0
    var right = 0.0
    var bottom = 0.0

    var isValid: Bool {
        [left, top, right, bottom].allSatisfy { (-10...0.99).contains($0) } &&
            left + right <= 0.99 && top + bottom <= 0.99
    }

    static func filling(image: CGSize, frame: CGSize) -> Self {
        let imageRatio = image.width / image.height
        let frameRatio = frame.width / frame.height
        if imageRatio > frameRatio {
            let edge = min(0.495, (1 - frameRatio / imageRatio) / 2)
            return Self(left: edge, right: edge)
        }
        let edge = min(0.495, (1 - imageRatio / frameRatio) / 2)
        return Self(top: edge, bottom: edge)
    }

    func imageRect(inside frame: CGRect) -> CGRect {
        let width = frame.width / (1 - left - right)
        let height = frame.height / (1 - top - bottom)
        return CGRect(x: frame.minX - left * width, y: frame.minY - bottom * height,
                      width: width, height: height)
    }
}

enum ResizeCorner: CaseIterable, Hashable {
    case topLeft, topRight, bottomLeft, bottomRight

    var left: Bool { self == .topLeft || self == .bottomLeft }
    var top: Bool { self == .topLeft || self == .topRight }

    func resized(_ frame: CGRect, translation: CGSize, proportional: Bool, fromCenter: Bool = false) -> CGRect {
        let factor: CGFloat = fromCenter ? 2 : 1
        let deltaX = translation.width * (left ? -1 : 1) * factor
        let deltaY = translation.height * (top ? -1 : 1) * factor
        var width = min(1920, max(min(12, frame.width), frame.width + deltaX))
        var height = min(1080, max(min(12, frame.height), frame.height + deltaY))
        if proportional {
            let xScale = deltaX / max(1, frame.width)
            let yScale = deltaY / max(1, frame.height)
            let preferred = 1 + (abs(xScale) >= abs(yScale) ? xScale : yScale)
            let minimum = max(min(12, frame.width) / max(1, frame.width), min(12, frame.height) / max(1, frame.height))
            let maximum = max(1, min(1920 / max(1, frame.width), 1080 / max(1, frame.height)))
            let scale = min(maximum, max(minimum, preferred))
            width = frame.width * scale
            height = frame.height * scale
        }
        if fromCenter {
            return CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
        }
        return CGRect(x: left ? frame.maxX - width : frame.minX, y: top ? frame.maxY - height : frame.minY,
                      width: width, height: height)
    }
}

enum ResizeHandle: CaseIterable, Hashable {
    case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight

    static func active(proportional: Bool) -> [Self] {
        proportional ? [.topLeft, .topRight, .bottomLeft, .bottomRight] : allCases
    }

    var isVerticalEdge: Bool { self == .top || self == .bottom }
    var isHorizontalEdge: Bool { self == .left || self == .right }

    func position(in frame: CGRect) -> CGPoint {
        let x: CGFloat
        switch self {
        case .topLeft, .left, .bottomLeft: x = frame.minX
        case .top, .bottom: x = frame.midX
        case .topRight, .right, .bottomRight: x = frame.maxX
        }
        let y: CGFloat
        switch self {
        case .topLeft, .top, .topRight: y = frame.minY
        case .left, .right: y = frame.midY
        case .bottomLeft, .bottom, .bottomRight: y = frame.maxY
        }
        return CGPoint(x: x, y: y)
    }

    func resized(_ frame: CGRect, translation: CGSize, proportional: Bool, fromCenter: Bool = false) -> CGRect {
        let factor: CGFloat = fromCenter ? 2 : 1
        switch self {
        case .topLeft: return ResizeCorner.topLeft.resized(frame, translation: translation, proportional: proportional, fromCenter: fromCenter)
        case .topRight: return ResizeCorner.topRight.resized(frame, translation: translation, proportional: proportional, fromCenter: fromCenter)
        case .bottomLeft: return ResizeCorner.bottomLeft.resized(frame, translation: translation, proportional: proportional, fromCenter: fromCenter)
        case .bottomRight: return ResizeCorner.bottomRight.resized(frame, translation: translation, proportional: proportional, fromCenter: fromCenter)
        case .left:
            let width = min(1920, max(min(12, frame.width), frame.width - translation.width * factor))
            return CGRect(x: fromCenter ? frame.midX - width / 2 : frame.maxX - width, y: frame.minY, width: width, height: frame.height)
        case .right:
            let width = min(1920, max(min(12, frame.width), frame.width + translation.width * factor))
            return CGRect(x: fromCenter ? frame.midX - width / 2 : frame.minX, y: frame.minY, width: width, height: frame.height)
        case .top:
            let height = min(1080, max(min(12, frame.height), frame.height - translation.height * factor))
            return CGRect(x: frame.minX, y: fromCenter ? frame.midY - height / 2 : frame.maxY - height, width: frame.width, height: height)
        case .bottom:
            let height = min(1080, max(min(12, frame.height), frame.height + translation.height * factor))
            return CGRect(x: frame.minX, y: fromCenter ? frame.midY - height / 2 : frame.minY, width: frame.width, height: height)
        }
    }
}

enum CanvasRotation {
    static func normalized(_ angle: Double) -> Double {
        guard angle.isFinite else { return 0 }
        var value = angle.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value <= -180 { value += 360 }
        return abs(value) < 0.0001 ? 0 : value
    }

    static func angle(center: CGPoint, start: CGPoint, current: CGPoint,
                      initial: Double, snapFifteenDegrees: Bool) -> Double {
        let startDistance = hypot(start.x - center.x, start.y - center.y)
        let currentDistance = hypot(current.x - center.x, current.y - center.y)
        guard startDistance > 0.5, currentDistance > 0.5 else { return normalized(initial) }
        let startRadians = atan2(start.y - center.y, start.x - center.x)
        let currentRadians = atan2(current.y - center.y, current.x - center.x)
        let deltaDegrees = Double(currentRadians - startRadians) * 180 / .pi
        var target = normalized(initial + deltaDegrees)
        if snapFifteenDegrees {
            target = normalized((target / 15).rounded() * 15)
        }
        return (target * 10).rounded() / 10
    }
}

enum ObjectAlignment: CaseIterable {
    case left, center, right, top, middle, bottom

    var title: String {
        switch self {
        case .left: "左对齐"
        case .center: "水平居中"
        case .right: "右对齐"
        case .top: "顶端对齐"
        case .middle: "垂直居中"
        case .bottom: "底端对齐"
        }
    }
}

enum ObjectSizeMatch: CaseIterable {
    case width, height, both

    var title: String {
        switch self {
        case .width: "等宽"
        case .height: "等高"
        case .both: "等宽等高"
        }
    }
}

extension Slide {
    mutating func alignObjects(_ ids: Set<UUID>, alignment: ObjectAlignment) {
        let members = objects.filter { ids.contains($0.id) && !$0.isLocked }
        guard members.count > 1,
              let minX = members.map(\.x).min(),
              let maxX = members.map({ $0.x + $0.width }).max(),
              let minY = members.map(\.y).min(),
              let maxY = members.map({ $0.y + $0.height }).max() else { return }
        let midX = (minX + maxX) / 2
        let midY = (minY + maxY) / 2
        for idx in objects.indices where ids.contains(objects[idx].id) && !objects[idx].isLocked {
            switch alignment {
            case .left:
                objects[idx].x = min(10_000, max(-10_000, minX))
            case .center:
                objects[idx].x = min(10_000, max(-10_000, midX - objects[idx].width / 2))
            case .right:
                objects[idx].x = min(10_000, max(-10_000, maxX - objects[idx].width))
            case .top:
                objects[idx].y = min(10_000, max(-10_000, minY))
            case .middle:
                objects[idx].y = min(10_000, max(-10_000, midY - objects[idx].height / 2))
            case .bottom:
                objects[idx].y = min(10_000, max(-10_000, maxY - objects[idx].height))
            }
        }
        resolveConnectorAttachments()
    }

    mutating func matchObjectSizes(_ ids: Set<UUID>, match: ObjectSizeMatch, primaryID: UUID? = nil) {
        let eligible = objects.filter { ids.contains($0.id) && !$0.isLocked && $0.kind != .connector }
        guard eligible.count > 1 else { return }
        let reference = primaryID.flatMap { pid in eligible.first { $0.id == pid } } ?? eligible[0]
        let targetWidth = min(10_000, max(1, reference.width))
        let targetHeight = min(10_000, max(1, reference.height))
        for idx in objects.indices where ids.contains(objects[idx].id) && !objects[idx].isLocked && objects[idx].kind != .connector {
            switch match {
            case .width:
                objects[idx].width = targetWidth
            case .height:
                objects[idx].height = targetHeight
            case .both:
                objects[idx].width = targetWidth
                objects[idx].height = targetHeight
            }
        }
        resolveConnectorAttachments()
    }

    func selectableObjectIDs(excluding hidden: Set<UUID> = []) -> [UUID] {
        objects.filter { !$0.isLocked && !hidden.contains($0.id) }.map(\.id)
    }

    @discardableResult
    mutating func removeObjects(_ ids: Set<UUID>) -> Bool {
        let removable = Set(objects.filter { ids.contains($0.id) && !$0.isLocked }.map(\.id))
        guard !removable.isEmpty else { return false }
        objects.removeAll { removable.contains($0.id) }
        resolveConnectorAttachments()
        return true
    }

    @discardableResult
    mutating func changeObjectLayers(_ ids: Set<UUID>, step: ObjectLayerStep) -> Bool {
        let moving = Set(objects.filter { ids.contains($0.id) && !$0.isLocked }.map(\.id))
        guard !moving.isEmpty else { return false }
        let before = objects
        switch step {
        case .toFront:
            let selected = objects.filter { moving.contains($0.id) }
            objects.removeAll { moving.contains($0.id) }
            objects.append(contentsOf: selected)
        case .toBack:
            let selected = objects.filter { moving.contains($0.id) }
            objects.removeAll { moving.contains($0.id) }
            objects.insert(contentsOf: selected, at: 0)
        case .forward:
            let indices = objects.indices.filter { moving.contains(objects[$0].id) }
            for idx in indices.reversed() {
                if idx + 1 < objects.count && !moving.contains(objects[idx + 1].id) {
                    objects.swapAt(idx, idx + 1)
                }
            }
        case .backward:
            let indices = objects.indices.filter { moving.contains(objects[$0].id) }
            for idx in indices {
                if idx - 1 >= 0 && !moving.contains(objects[idx - 1].id) {
                    objects.swapAt(idx, idx - 1)
                }
            }
        }
        return objects != before
    }
}

enum ObjectLayerStep: CaseIterable {
    case toFront, forward, backward, toBack

    var title: String {
        switch self {
        case .toFront: "置于顶层"
        case .forward: "上移一层"
        case .backward: "下移一层"
        case .toBack: "置于底层"
        }
    }
}

struct SlideClipboard: Codable {
    var slides: [Slide]
    var images: [UUID: Data]
    var canvas: SlideCanvas?

    init(slides: [Slide], images: [UUID: Data], canvas: SlideCanvas? = nil) {
        self.slides = slides
        self.canvas = canvas
        let assetIDs = Set(slides.flatMap { ($0.objects + ($0.originalPDFPage?.objects ?? [])).compactMap(\.imageID) })
        self.images = images.filter { assetIDs.contains($0.key) }
    }

    func validated() throws -> Self {
        guard !slides.isEmpty, slides.count <= 500 else { throw CocoaError(.fileReadCorruptFile) }
        let value = try Deck(slides: slides, images: images, canvas: canvas).validated()
        return Self(slides: value.slides, images: value.images, canvas: canvas)
    }

    func pastedObjects(into deck: inout Deck, offset: CGSize = CGSize(width: 16, height: 16)) -> [SlideObject] {
        let copiedSlides = copies(into: &deck)
        guard copiedSlides.count == 1, var tempSlide = copiedSlides.first, !tempSlide.objects.isEmpty else { return [] }
        let dx = Double(offset.width)
        let dy = Double(offset.height)
        for idx in tempSlide.objects.indices {
            tempSlide.objects[idx].x = min(10_000, max(-10_000, tempSlide.objects[idx].x + dx))
            tempSlide.objects[idx].y = min(10_000, max(-10_000, tempSlide.objects[idx].y + dy))
        }
        tempSlide.resolveConnectorAttachments()
        return tempSlide.objects
    }

    func copies(into deck: inout Deck, preservingImportReport: Bool = false) -> [Slide] {
        var assetMap: [UUID: UUID] = [:]
        for (id, data) in images {
            let target = deck.images[id].map { $0 != data } == true ? UUID() : id
            assetMap[id] = target
            deck.images[target] = data
        }
        let source = canvas ?? .widescreen
        let target = deck.pageCanvas
        return slides.map { slide in
            var copy = slide
            copy.id = UUID()
            var groups: [UUID: UUID] = [:]
            let ids = Dictionary(uniqueKeysWithValues: slide.objects.map { ($0.id, UUID()) })
            if preservingImportReport, let report = slide.importReport {
                copy.importReport = .init(sourceName: report.sourceName, sourcePage: report.sourcePage,
                                          diagnostics: report.diagnostics.map { diagnostic in
                    .init(kind: diagnostic.kind, detail: diagnostic.detail, objectID: diagnostic.objectID.flatMap { ids[$0] },
                          recordedImpact: diagnostic.impact)
                }, repair: report.repair)
            } else {
                copy.importReport = nil
            }
            copy.objects = slide.objects.map { object in
                var result = source.fitting(object, into: target)
                result.id = ids[object.id] ?? UUID()
                func copiedAttachment(_ link: SlideConnector.Attachment?) -> SlideConnector.Attachment? {
                    guard let link, let id = ids[link.objectID] else { return nil }
                    return .init(objectID: id, edge: link.edge)
                }
                if let line = result.connector {
                    result.connector?.startAttachment = copiedAttachment(line.startAttachment)
                    result.connector?.endAttachment = copiedAttachment(line.endAttachment)
                }
                if let group = object.groupID {
                    let copy = groups[group] ?? UUID()
                    groups[group] = copy
                    result.groupID = copy
                }
                if let asset = object.imageID { result.imageID = assetMap[asset] ?? asset }
                return result
            }
            if let original = slide.originalPDFPage {
                let objects = original.objects.map { object in
                    var result = source.fitting(object, into: target)
                    if let asset = result.imageID { result.imageID = assetMap[asset] ?? asset }
                    return result
                }
                copy.originalPDFPage = .init(background: original.background, objects: objects, previousRepair: nil)
            }
            return copy
        }
    }
}

struct SlideOverviewSection: Identifiable, Equatable {
    struct Entry: Identifiable, Equatable {
        let index: Int
        let slide: Slide
        var id: UUID { slide.id }
    }

    let id: UUID
    let sectionName: String
    let entries: [Entry]

    var displayTitle: String {
        let trimmed = sectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未分章" : trimmed
    }
}

extension Deck {
    var hasNamedSections: Bool {
        slides.contains { !$0.section.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func overviewSections() -> [SlideOverviewSection] {
        var groups: [SlideOverviewSection] = []
        var currentEntries: [SlideOverviewSection.Entry] = []
        var currentName = ""
        for (idx, slide) in slides.enumerated() {
            if currentEntries.isEmpty {
                currentName = slide.section
                currentEntries = [.init(index: idx, slide: slide)]
            } else if slide.section == currentName {
                currentEntries.append(.init(index: idx, slide: slide))
            } else {
                groups.append(SlideOverviewSection(id: currentEntries[0].id, sectionName: currentName, entries: currentEntries))
                currentName = slide.section
                currentEntries = [.init(index: idx, slide: slide)]
            }
        }
        if !currentEntries.isEmpty {
            groups.append(SlideOverviewSection(id: currentEntries[0].id, sectionName: currentName, entries: currentEntries))
        }
        return groups
    }

    mutating func moveSelectedSlides(_ ids: Set<UUID>, by delta: Int) {
        guard !ids.isEmpty, abs(delta) == 1 else { return }
        let offsets = slides.indices.filter { ids.contains(slides[$0].id) }
        guard let first = offsets.first, let last = offsets.last,
              first + delta >= 0, last + delta < slides.count else { return }
        for index in delta < 0 ? offsets : Array(offsets.reversed()) {
            slides.swapAt(index, index + delta)
        }
    }

    @discardableResult
    mutating func reorderSlides(_ movingIDs: Set<UUID>, primary: UUID, to target: UUID, adoptSection: Bool = false) -> Bool {
        let effective = movingIDs.contains(primary) ? movingIDs : [primary]
        guard !effective.contains(target),
              let primaryIndex = slides.firstIndex(where: { $0.id == primary }),
              let targetIndex = slides.firstIndex(where: { $0.id == target }) else { return false }
        let insertAfter = primaryIndex < targetIndex
        let targetSection = slides[targetIndex].section
        var extracted = slides.filter { effective.contains($0.id) }
        guard !extracted.isEmpty else { return false }
        if adoptSection {
            for idx in extracted.indices {
                extracted[idx].section = targetSection
            }
        }
        var remaining = slides.filter { !effective.contains($0.id) }
        guard let destination = remaining.firstIndex(where: { $0.id == target }) else { return false }
        remaining.insert(contentsOf: extracted, at: destination + (insertAfter ? 1 : 0))
        guard remaining != slides else { return false }
        slides = remaining
        return true
    }

    @discardableResult
    mutating func reorderSlidesToSlot(
        _ movingIDs: Set<UUID>,
        primary: UUID,
        target: UUID,
        after: Bool,
        adoptSection: Bool = false
    ) -> Bool {
        let effective = movingIDs.contains(primary) ? movingIDs : [primary]
        guard !effective.contains(target),
              slides.contains(where: { $0.id == primary }),
              let targetIndex = slides.firstIndex(where: { $0.id == target }) else { return false }
        let targetSection = slides[targetIndex].section
        var extracted = slides.filter { effective.contains($0.id) }
        guard !extracted.isEmpty else { return false }
        if adoptSection {
            for idx in extracted.indices {
                extracted[idx].section = targetSection
            }
        }
        var remaining = slides.filter { !effective.contains($0.id) }
        guard let destination = remaining.firstIndex(where: { $0.id == target }) else { return false }
        remaining.insert(contentsOf: extracted, at: destination + (after ? 1 : 0))
        guard remaining != slides else { return false }
        slides = remaining
        return true
    }
}

struct SidebarPageSelection: Equatable {
    enum Click {
        case single, toggle, range, extendRange
    }

    var current: UUID
    var selected: Set<UUID>
    var anchor: UUID

    mutating func click(_ page: UUID, in visible: [UUID], mode: Click) {
        guard let target = visible.firstIndex(of: page) else { return }
        switch mode {
        case .single:
            current = page
            selected = [page]
            anchor = page
        case .toggle:
            if selected.contains(page) && selected.count > 1 {
                selected.remove(page)
                if current == page {
                    current = visible.enumerated().filter { selected.contains($0.element) }
                        .min { abs($0.offset - target) < abs($1.offset - target) }?.element ?? page
                    if current == page { selected = [page] }
                }
            } else {
                selected.insert(page)
                current = page
            }
            anchor = current
        case .range, .extendRange:
            let start = visible.firstIndex(of: anchor) ?? visible.firstIndex(of: current) ?? target
            let range = Set(visible[min(start, target)...max(start, target)])
            selected = mode == .extendRange ? selected.union(range) : range
            current = page
            anchor = visible[start]
        }
    }
}

enum SlidePageNumber {
    static func parse(_ input: String, pageCount: Int) -> Int? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? trimmed
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let page = Int(digits), page >= 1, page <= pageCount else { return nil }
        return page
    }
}

struct SlideVisitHistory {
    private var back: [UUID] = []
    private var forward: [UUID] = []

    mutating func visit(from current: UUID, to target: UUID) {
        guard current != target else { return }
        Self.push(current, onto: &back)
        forward.removeAll()
    }

    mutating func step(from current: UUID, backward: Bool, available: Set<UUID>) -> UUID? {
        if backward {
            while let page = back.popLast() {
                if page != current && available.contains(page) {
                    Self.push(current, onto: &forward)
                    return page
                }
            }
        } else {
            while let page = forward.popLast() {
                if page != current && available.contains(page) {
                    Self.push(current, onto: &back)
                    return page
                }
            }
        }
        return nil
    }

    private static func push(_ page: UUID, onto stack: inout [UUID]) {
        if stack.last != page { stack.append(page) }
        if stack.count > 100 { stack.removeFirst(stack.count - 100) }
    }
}
