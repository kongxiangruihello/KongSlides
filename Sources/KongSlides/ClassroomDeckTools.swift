import AppKit
import Foundation

enum ClassroomSlideFilter: String, CaseIterable, Identifiable {
    case all = "全部页面"
    case missingNotes = "没有讲稿"
    case missingCitation = "缺少出处"
    case backup = "备用页"
    case importIssues = "待处理导入问题"
    case teacherOnly = "教师专用页"

    var id: Self { self }

    func includes(_ slide: Slide) -> Bool {
        switch self {
        case .all: true
        case .missingNotes: slide.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .missingCitation: slide.citation?.reference.isEmpty != false
        case .backup: slide.isBackup
        case .importIssues: slide.importReport?.repair == nil && slide.importReport?.diagnostics.isEmpty == false
        case .teacherOnly: slide.teacherOnly == true
        }
    }
}

enum DeckTextField: String, CaseIterable, Identifiable {
    case body = "正文"
    case notes = "讲稿"
    case section = "章名"
    var id: Self { self }
}

struct DeckTextMatch: Identifiable {
    struct ID: Hashable {
        let page: UUID
        let object: UUID?
        let field: DeckTextField
        var cell: String?
        let range: NSRange
    }

    let id: ID
    let number: Int
    let snippet: String
    let original: String
}

extension Deck {
    func matchingText(_ query: String, fields: Set<DeckTextField>, pages: Set<UUID>) -> [DeckTextMatch] {
        guard !query.isEmpty else { return [] }
        return slides.enumerated().flatMap { index, slide -> [DeckTextMatch] in
            guard pages.contains(slide.id) else { return [] }
            func results(_ value: String, field: DeckTextField, object: UUID? = nil, cell: String? = nil) -> [DeckTextMatch] {
                guard fields.contains(field) else { return [] }
                let source = value as NSString
                var offset = 0
                var matches: [DeckTextMatch] = []
                while offset < source.length {
                    let range = source.range(of: query, options: .caseInsensitive,
                                             range: NSRange(location: offset, length: source.length - offset))
                    guard range.location != NSNotFound, range.length > 0 else { break }
                    let low = max(0, range.location - 18)
                    let high = min(source.length, NSMaxRange(range) + 24)
                    let snippet = source.substring(with: source.rangeOfComposedCharacterSequences(
                        for: NSRange(location: low, length: high - low)))
                    matches.append(.init(id: .init(page: slide.id, object: object, field: field, cell: cell, range: range),
                                         number: index + 1, snippet: snippet,
                                         original: source.substring(with: range)))
                    offset = NSMaxRange(range)
                }
                return matches
            }
            return results(slide.section, field: .section) + results(slide.speakerNotes, field: .notes) +
                slide.objects.filter { !$0.isLocked }.flatMap { object in
                    if let table = object.table {
                        return table.cells.flatMap { results($0.text, field: .body, object: object.id, cell: $0.id) }
                    }
                    return object.kind == .text ? results(object.text, field: .body, object: object.id) : []
                }
        }
    }

    mutating func replace(_ matches: [DeckTextMatch], with replacement: String) {
        let byPage = Dictionary(grouping: matches, by: \.id.page)
        for index in slides.indices {
            guard let pageMatches = byPage[slides[index].id] else { continue }
            for match in pageMatches.sorted(by: { $0.id.range.location > $1.id.range.location }) {
                func updated(_ text: String) -> String? {
                    let source = text as NSString
                    guard NSMaxRange(match.id.range) <= source.length,
                          source.substring(with: match.id.range) == match.original else { return nil }
                    return source.replacingCharacters(in: match.id.range, with: replacement)
                }
                switch match.id.field {
                case .body:
                    guard let object = slides[index].objects.firstIndex(where: { $0.id == match.id.object && !$0.isLocked }) else { continue }
                    if let cellID = match.id.cell, var table = slides[index].objects[object].table,
                       let cell = table.cells.firstIndex(where: { $0.id == cellID }), let value = updated(table.cells[cell].text) {
                        table.cells[cell].replaceText(with: value)
                        slides[index].objects[object].table = table
                    } else if match.id.cell == nil, let value = updated(slides[index].objects[object].text) {
                        slides[index].objects[object].replaceText(with: value)
                    }
                case .notes:
                    if let value = updated(slides[index].speakerNotes) { slides[index].speakerNotes = value }
                case .section:
                    if let value = updated(slides[index].section) { slides[index].section = value }
                }
            }
        }
    }

    func selectingPages(_ ids: Set<UUID>) -> Deck {
        var copy = self
        copy.slides = slides.filter { ids.contains($0.id) }
        return copy
    }

    func studentCopy(hideTeacherContent: Bool, includeBackups: Bool) -> Deck {
        var copy = self
        copy.slides.removeAll { (!includeBackups && $0.isBackup) || (hideTeacherContent && $0.teacherOnly == true) }
        if hideTeacherContent {
            for index in copy.slides.indices {
                copy.slides[index].objects.removeAll { $0.teacherOnly == true }
                copy.slides[index].speakerNotes = ""
                copy.slides[index].citation?.commentary = ""
            }
        }
        return copy
    }

    mutating func applyBatchStyle(to pages: Set<UUID>, titleSize: Double?, bodyColor: String?, background: String?, showFooter: Bool? = nil) {
        for index in slides.indices where pages.contains(slides[index].id) {
            if let background { slides[index].background = background }
            if let showFooter { slides[index].courseFooterHidden = showFooter ? nil : true }
            let text = slides[index].objects.indices.filter {
                slides[index].objects[$0].kind == .text && slides[index].objects[$0].decorationSource == nil &&
                    slides[index].objects[$0].isCourseFooter != true
            }
            if let title = text.first, let titleSize, !slides[index].objects[title].isLocked {
                slides[index].objects[title].formatCharacters(in: []) { $0.size = titleSize }
            }
            if let bodyColor {
                for object in text.dropFirst() where !slides[index].objects[object].isLocked {
                    slides[index].objects[object].formatCharacters(in: []) { $0.color = bodyColor }
                }
            }
        }
    }

    mutating func refreshCourseFooters() {
        guard courseFooter != nil || slides.contains(where: { $0.objects.contains(where: { $0.isCourseFooter == true }) }) else { return }
        let canvas = pageCanvas
        var number = 0
        for index in slides.indices {
            let previous = slides[index].objects.first { $0.isCourseFooter == true }
            slides[index].objects.removeAll { $0.isCourseFooter == true }
            guard let footer = courseFooter, !slides[index].isBackup || footer.includeBackups else { continue }
            number += 1
            let chapterStart = index == 0 || slides[index - 1].section != slides[index].section
            if slides[index].courseFooterHidden == true || (footer.hideChapterOpeners && chapterStart) { continue }
            var parts = [footer.course, footer.term]
            if footer.showChapter { parts.append(slides[index].section) }
            if footer.showNumber { parts.append("第 \(number) 页") }
            let value = parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
            guard !value.isEmpty else { continue }
            let pageHeight = max(12, min(21, canvas.height * 0.05))
            let bottomInset: Double = slides[index].citation?.reference.isEmpty == false ? 24 : 2
            var object = SlideObject(id: previous?.id ?? UUID(), x: canvas.width * 0.04,
                                     y: max(0, canvas.height - pageHeight - bottomInset), width: max(1, canvas.width * 0.92),
                                     height: pageHeight, text: value, fontSize: max(8, min(12, pageHeight - 3)),
                                     color: Palette.ink, locked: true)
            object.isCourseFooter = true
            slides[index].objects.append(object)
        }
    }
}

struct CourseFooter: Codable, Equatable {
    var course = ""
    var term = ""
    var showChapter = true
    var showNumber = true
    var includeBackups = false
    var hideChapterOpeners = false
}

struct RestorablePDFPage: Codable, Equatable {
    let background: String
    let objects: [SlideObject]
    let previousRepair: SlideImportReport.Repair?
}

struct ClassroomShow: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var pages: [UUID]

    func positions(in deck: Deck) -> [Int] {
        let indices = Dictionary(uniqueKeysWithValues: deck.slides.enumerated().map { ($0.element.id, $0.offset) })
        var seen = Set<UUID>()
        return pages.compactMap { seen.insert($0).inserted ? indices[$0] : nil }
    }
}

struct ClassroomReview: Codable, Equatable {
    struct Chapter: Codable, Equatable, Identifiable {
        var id: UUID
        var title: String
        var plannedMinutes: Int?
        var seconds: TimeInterval
    }

    let date: Date
    let lastPage: UUID
    let visited: [UUID]
    let skipped: [UUID]
    let chapters: [Chapter]
    var resumePage: UUID?
}

struct CanvasSnap {
    var delta: CGSize
    var x: CGFloat?
    var y: CGFloat?
    var xLabel: String?
    var yLabel: String?

    var xSpacing: [ClosedRange<CGFloat>] = []
    var ySpacing: [ClosedRange<CGFloat>] = []

    private struct Target {
        let location: CGFloat
        var spans: [ClosedRange<CGFloat>] = []
    }

    private struct Match {
        let shift: CGFloat
        let target: Target
        let label: String
    }

    static func move(_ moved: CGRect, by delta: CGSize, anchors: [CGRect], tolerance: CGFloat) -> Self {
        let candidate = moved.offsetBy(dx: delta.width, dy: delta.height)
        func nearest(_ coordinates: [CGFloat], to targets: [Target], labels: [String]) -> Match? {
            var best: Match?
            for (index, source) in coordinates.enumerated() {
                for target in targets {
                    let shift = target.location - source
                    if abs(shift) <= tolerance && (best == nil || abs(shift) < abs(best?.shift ?? 0)) {
                        best = .init(shift: shift, target: target, label: labels[index])
                    }
                }
            }
            return best
        }

        func spacing(start: (CGRect) -> CGFloat, end: (CGRect) -> CGFloat, size: CGFloat) -> [Target] {
            let ordered = anchors.sorted { start($0) < start($1) }
            return zip(ordered, ordered.dropFirst()).flatMap { left, right -> [Target] in
                let leftEnd = end(left)
                let rightStart = start(right)
                let gap = rightStart - leftEnd
                guard gap > 0 else { return [] }
                let beforeEnd = start(left) - gap
                let afterStart = end(right) + gap
                var markers = [
                    Target(location: beforeEnd - size / 2, spans: [beforeEnd...start(left), leftEnd...rightStart]),
                    Target(location: afterStart + size / 2, spans: [leftEnd...rightStart, end(right)...afterStart])
                ]
                if gap >= size {
                    let begin = leftEnd + (gap - size) / 2
                    let finish = min(rightStart, begin + size)
                    markers.append(.init(location: (leftEnd + rightStart) / 2, spans: [leftEnd...begin, finish...rightStart]))
                }
                return markers
            }
        }

        func axis(_ points: [CGFloat], aligned: [CGFloat], labels: [String], spaced: [Target], spacingLabel: String) -> Match? {
            let edge = nearest(points, to: aligned.map { Target(location: $0) }, labels: labels)
            let gap = nearest([points[1]], to: spaced, labels: [spacingLabel])
            guard let edge, let gap else { return edge ?? gap }
            return abs(edge.shift) < abs(gap.shift) ? edge : gap
        }

        let x = axis([candidate.minX, candidate.midX, candidate.maxX],
                     aligned: anchors.flatMap { [$0.minX, $0.midX, $0.maxX] }, labels: ["左边缘", "水平居中", "右边缘"],
                     spaced: spacing(start: \.minX, end: \.maxX, size: candidate.width), spacingLabel: "水平等距")
        let y = axis([candidate.minY, candidate.midY, candidate.maxY],
                     aligned: anchors.flatMap { [$0.minY, $0.midY, $0.maxY] }, labels: ["上边缘", "垂直居中", "下边缘"],
                     spaced: spacing(start: \.minY, end: \.maxY, size: candidate.height), spacingLabel: "垂直等距")
        return Self(delta: CGSize(width: delta.width + (x?.shift ?? 0), height: delta.height + (y?.shift ?? 0)),
                    x: x?.target.location, y: y?.target.location, xLabel: x?.label, yLabel: y?.label,
                    xSpacing: x?.target.spans ?? [], ySpacing: y?.target.spans ?? [])
    }

    static func resize(
        original: CGRect,
        proposed: CGRect,
        handle: ResizeHandle,
        siblingAnchors: [CGRect],
        canvasRect: CGRect,
        proportional: Bool,
        fromCenter: Bool,
        tolerance: CGFloat = 6
    ) -> (frame: CGRect, guide: CanvasSnap?) {
        let allAnchors = siblingAnchors + [canvasRect]
        let xLines = allAnchors.flatMap { [$0.minX, $0.midX, $0.maxX] }
        let yLines = allAnchors.flatMap { [$0.minY, $0.midY, $0.maxY] }

        let movesLeft = handle == .topLeft || handle == .left || handle == .bottomLeft
        let movesRight = handle == .topRight || handle == .right || handle == .bottomRight
        let movesTop = handle == .topLeft || handle == .top || handle == .topRight
        let movesBottom = handle == .bottomLeft || handle == .bottom || handle == .bottomRight

        struct EdgeHit {
            let newLength: CGFloat
            let guideLine: CGFloat
            let label: String
            let distance: CGFloat
        }

        func bestHorizontalHit() -> EdgeHit? {
            guard movesLeft || movesRight else { return nil }
            var best: EdgeHit?
            func consider(newWidth: CGFloat, line: CGFloat, label: String, dist: CGFloat) {
                guard dist <= tolerance, newWidth >= 12, newWidth <= 1920 else { return }
                if best == nil || dist < best!.distance {
                    best = EdgeHit(newLength: newWidth, guideLine: line, label: label, distance: dist)
                }
            }
            if fromCenter {
                for line in xLines {
                    if movesRight {
                        let dist = abs(line - proposed.maxX)
                        let half = line - original.midX
                        if half > 6 { consider(newWidth: half * 2, line: line, label: "右边缘", dist: dist) }
                    }
                    if movesLeft {
                        let dist = abs(line - proposed.minX)
                        let half = original.midX - line
                        if half > 6 { consider(newWidth: half * 2, line: line, label: "左边缘", dist: dist) }
                    }
                }
            } else if movesRight {
                for line in xLines {
                    consider(newWidth: line - original.minX, line: line, label: "右边缘", dist: abs(line - proposed.maxX))
                }
            } else if movesLeft {
                for line in xLines {
                    consider(newWidth: original.maxX - line, line: line, label: "左边缘", dist: abs(line - proposed.minX))
                }
            }
            for sib in siblingAnchors where sib.width >= 12 {
                let dist = abs(sib.width - proposed.width)
                let guideX: CGFloat
                if fromCenter {
                    guideX = movesLeft ? original.midX - sib.width / 2 : original.midX + sib.width / 2
                } else {
                    guideX = movesLeft ? original.maxX - sib.width : original.minX + sib.width
                }
                consider(newWidth: sib.width, line: guideX, label: "等宽 \(Int(sib.width.rounded()))", dist: dist)
            }
            return best
        }

        func bestVerticalHit() -> EdgeHit? {
            guard movesTop || movesBottom else { return nil }
            var best: EdgeHit?
            func consider(newHeight: CGFloat, line: CGFloat, label: String, dist: CGFloat) {
                guard dist <= tolerance, newHeight >= 12, newHeight <= 1080 else { return }
                if best == nil || dist < best!.distance {
                    best = EdgeHit(newLength: newHeight, guideLine: line, label: label, distance: dist)
                }
            }
            if fromCenter {
                for line in yLines {
                    if movesBottom {
                        let dist = abs(line - proposed.maxY)
                        let half = line - original.midY
                        if half > 6 { consider(newHeight: half * 2, line: line, label: "下边缘", dist: dist) }
                    }
                    if movesTop {
                        let dist = abs(line - proposed.minY)
                        let half = original.midY - line
                        if half > 6 { consider(newHeight: half * 2, line: line, label: "上边缘", dist: dist) }
                    }
                }
            } else if movesBottom {
                for line in yLines {
                    consider(newHeight: line - original.minY, line: line, label: "下边缘", dist: abs(line - proposed.maxY))
                }
            } else if movesTop {
                for line in yLines {
                    consider(newHeight: original.maxY - line, line: line, label: "上边缘", dist: abs(line - proposed.minY))
                }
            }
            for sib in siblingAnchors where sib.height >= 12 {
                let dist = abs(sib.height - proposed.height)
                let guideY: CGFloat
                if fromCenter {
                    guideY = movesTop ? original.midY - sib.height / 2 : original.midY + sib.height / 2
                } else {
                    guideY = movesTop ? original.maxY - sib.height : original.minY + sib.height
                }
                consider(newHeight: sib.height, line: guideY, label: "等高 \(Int(sib.height.rounded()))", dist: dist)
            }
            return best
        }

        let xHit = bestHorizontalHit()
        let yHit = bestVerticalHit()
        guard xHit != nil || yHit != nil else { return (proposed, nil) }

        var finalWidth = proposed.width
        var finalHeight = proposed.height
        var snapX: CGFloat?
        var snapY: CGFloat?
        var labelX: String?
        var labelY: String?

        if proportional && original.width > 1 && original.height > 1 {
            let aspect = original.height / original.width
            let pickX: Bool = {
                if let xHit, let yHit { return xHit.distance <= yHit.distance }
                return xHit != nil
            }()
            if pickX, let xHit {
                let candidateH = xHit.newLength * aspect
                if (12...1080).contains(candidateH) {
                    finalWidth = xHit.newLength
                    finalHeight = candidateH
                    snapX = xHit.guideLine
                    labelX = xHit.label
                }
            } else if let yHit {
                let candidateW = yHit.newLength / aspect
                if (12...1920).contains(candidateW) {
                    finalHeight = yHit.newLength
                    finalWidth = candidateW
                    snapY = yHit.guideLine
                    labelY = yHit.label
                }
            }
        } else {
            if let xHit {
                finalWidth = xHit.newLength
                snapX = xHit.guideLine
                labelX = xHit.label
            }
            if let yHit {
                finalHeight = yHit.newLength
                snapY = yHit.guideLine
                labelY = yHit.label
            }
        }

        let finalX: CGFloat = {
            if fromCenter && (movesLeft || movesRight) { return original.midX - finalWidth / 2 }
            if movesLeft { return original.maxX - finalWidth }
            return original.minX
        }()
        let finalY: CGFloat = {
            if fromCenter && (movesTop || movesBottom) { return original.midY - finalHeight / 2 }
            if movesTop { return original.maxY - finalHeight }
            return original.minY
        }()

        let snappedFrame = CGRect(x: finalX, y: finalY, width: finalWidth, height: finalHeight)
        guard snapX != nil || snapY != nil else { return (proposed, nil) }
        let guide = CanvasSnap(delta: .zero, x: snapX, y: snapY, xLabel: labelX, yLabel: labelY)
        return (snappedFrame, guide)
    }
}
