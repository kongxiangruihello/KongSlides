import Foundation

struct SlideSearchHit {
    let field: String
    let before: String
    let match: String
    let after: String
    var objectID: UUID? = nil
    var tableCellID: String? = nil
    var matchRange: Range<Int>? = nil

    static func first(on slide: Slide, query: String) -> Self? {
        guard !query.isEmpty else { return nil }
        func hit(_ value: String, field: String, objectID: UUID? = nil, tableCellID: String? = nil) -> Self? {
            guard let range = value.range(of: query, options: .caseInsensitive, locale: .current) else { return nil }
            let prefix = value[..<range.lowerBound].suffix(15)
            let suffix = value[range.upperBound...].prefix(23)
            let nsRange = NSRange(range, in: value)
            let utf16Range = nsRange.location..<NSMaxRange(nsRange)
            return Self(field: field, before: (prefix.count > 14 ? "…" : "") + String(prefix.suffix(14)),
                        match: String(value[range]), after: String(suffix.prefix(22)) + (suffix.count > 22 ? "…" : ""),
                        objectID: objectID, tableCellID: tableCellID, matchRange: utf16Range)
        }
        let titleObject = slide.objects.first {
            $0.hasRenderedText && $0.decorationSource == nil && $0.isCourseFooter != true && $0.sourcePreview != true
        }
        if let first = titleObject, let match = hit(first.text, field: "标题", objectID: first.id) { return match }
        if let match = hit(slide.title, field: "标题") { return match }
        if let match = hit(slide.section, field: "章节") { return match }
        for object in slide.objects {
            if object.hasRenderedText,
               let match = hit(object.text, field: object.kind == .rectangle ? "形状" : "正文", objectID: object.id) {
                return match
            }
            if let table = object.table {
                for cell in table.cells {
                    if let match = hit(cell.text, field: "表格", objectID: object.id, tableCellID: cell.id) { return match }
                }
            }
        }
        if let notes = hit(slide.speakerNotes, field: "讲稿") { return notes }
        if let citation = slide.citation {
            return hit(citation.reference, field: "出处") ?? hit(citation.quotation, field: "原文")
                ?? hit(citation.commentary, field: "注释")
        }
        return nil
    }
}

// The editor owns one index. Keep the previous value so Swift's array equality
// can take the shared-storage fast path between edits.
final class SlideDirectory {
    private var pages = [Slide]()
    private var chapters: [Slide] = []
    private var positions = [UUID: Int]()
    private var fields = [UUID: String]()
    private var query: String?
    private var hits = [UUID: SlideSearchHit]()
    private var selectedFilter: ClassroomSlideFilter?
    private var results = [Slide]()

    private func update(_ slides: [Slide]) {
        guard pages != slides else { return }
        var next = [UUID: Int]()
        next.reserveCapacity(slides.count)
        chapters.removeAll(keepingCapacity: true)
        let hasCachedFields = !fields.isEmpty
        for (offset, page) in slides.enumerated() {
            if hasCachedFields, fields[page.id] != nil, let old = positions[page.id], pages[old] != page {
                fields[page.id] = nil
            }
            next[page.id] = offset
            if !page.section.isEmpty && (offset == 0 || slides[offset - 1].section != page.section) {
                chapters.append(page)
            }
        }
        if hasCachedFields {
            for id in positions.keys where next[id] == nil { fields[id] = nil }
        }
        positions = next
        pages = slides
        query = nil
        selectedFilter = nil
        results = []
        hits.removeAll(keepingCapacity: true)
    }

    // The worker only reads a value snapshot. The live index stays on the editor thread.
    static func scan(_ pages: [Slide], term: String) throws -> [UUID: SlideSearchHit] {
        var found: [UUID: SlideSearchHit] = [:]
        for page in pages {
            try Task.checkCancellation()
            if let hit = SlideSearchHit.first(on: page, query: term) { found[page.id] = hit }
        }
        return found
    }

    func install(_ found: [UUID: SlideSearchHit], pages: [Slide], term: String) {
        update(pages)
        query = term
        hits = found
        selectedFilter = .all
        results = pages.filter { found[$0.id] != nil }
    }

    func chapterStarts(in slides: [Slide]) -> [Slide] {
        update(slides)
        return chapters
    }

    func position(_ id: UUID?, in slides: [Slide]) -> Int? {
        update(slides)
        return id.flatMap { positions[$0] }
    }

    func matching(_ slides: [Slide], filter: ClassroomSlideFilter, search: String) -> [Slide] {
        if filter == .all && search.isEmpty { return slides }
        update(slides)
        if query == search && selectedFilter == filter { return results }
        if query != search {
            hits.removeAll(keepingCapacity: true)
            if !search.isEmpty {
                for slide in slides {
                    if fields[slide.id] == nil {
                        var values = [slide.title, slide.section, slide.speakerNotes]
                        if let citation = slide.citation {
                            values += [citation.reference, citation.quotation, citation.commentary]
                        }
                        for object in slide.objects {
                            if object.hasRenderedText { values.append(object.text) }
                            if let table = object.table { values.append(contentsOf: table.cells.map(\.text)) }
                        }
                        fields[slide.id] = values.joined(separator: "\n")
                    }
                    if fields[slide.id]?.range(of: search, options: .caseInsensitive, locale: .current) != nil {
                        hits[slide.id] = SlideSearchHit.first(on: slide, query: search)
                    }
                }
            }
            query = search
        }
        selectedFilter = filter
        results = slides.filter { filter.includes($0) && (search.isEmpty || hits[$0.id] != nil) }
        return results
    }

    func findTarget(in matches: [Slide], current: UUID, direction: Int) -> UUID? {
        // If the user has browsed to a nonmatching neighbour, continue from there.
        if direction != 0, let here = positions[current], !matches.contains(where: { $0.id == current }) {
            if direction < 0 {
                return matches.last(where: { (positions[$0.id] ?? here) < here })?.id ?? matches.last?.id
            }
            return matches.first(where: { (positions[$0.id] ?? here) > here })?.id ?? matches.first?.id
        }
        return FindPage.target(in: matches, current: current, direction: direction)
    }

    func hit(_ slide: Slide, search: String) -> SlideSearchHit? {
        guard !search.isEmpty else { return nil }
        return query == search ? hits[slide.id] : SlideSearchHit.first(on: slide, query: search)
    }
}

enum FindPage {
    static func target(in matches: [Slide], current: UUID, direction: Int) -> UUID? {
        guard let index = matches.firstIndex(where: { $0.id == current }) else {
            return direction < 0 ? matches.last?.id : matches.first?.id
        }
        return matches[(index + direction + matches.count) % matches.count].id
    }
}
