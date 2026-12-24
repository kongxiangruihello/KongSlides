import Foundation

struct SlideCharacterStyle: Codable, Equatable {
    var italic = false
    var underline = false
    var strikethrough = false
    var highlight: String?
    var spacing = 0.0
    var baseline = 0.0

    var isValid: Bool {
        (-1...1).contains(baseline) && (-40...40).contains(spacing) &&
            (highlight.map { $0.utf8.count == 6 && Int($0, radix: 16) != nil } ?? true)
    }
}

struct SlideTextRun: Codable, Equatable {
    var start: Int
    var length: Int
    var size: Double?
    var bold: Bool
    var color: String
    var fontName: String?
    var baseline: Double = 0
    var characterStyle: SlideCharacterStyle?
    var usesSystemFont: Bool?

    var end: Int { start + length }

    func matchesStyle(_ other: Self) -> Bool {
        size == other.size && bold == other.bold && color == other.color &&
            fontName == other.fontName && baseline == other.baseline && characterStyle == other.characterStyle &&
            usesSystemFont == other.usesSystemFont
    }
}

extension SlideObject {
    static let fontSizeLadder: [Double] = [
        8, 9, 10, 11, 12, 13.5, 14, 16, 18, 20, 24, 28, 32, 36, 40, 44, 48, 54, 60, 66, 72, 80, 88, 96
    ]
    private static let bulletSymbols = ["•", "◦", "▪", "▫"]

    static func steppedFontSize(_ current: Double, increase: Bool) -> Double {
        if increase {
            if let next = fontSizeLadder.first(where: { $0 > current + 0.05 }) { return next }
            return min(200, (current + 8).rounded())
        } else {
            if let previous = fontSizeLadder.last(where: { $0 < current - 0.05 }) { return previous }
            return max(8, current <= 9 ? 8 : (current - 8).rounded())
        }
    }

    var baseTextStyle: SlideTextRun {
        var style = characterStyle
        let baseline = style?.baseline ?? 0
        style?.baseline = 0
        return SlideTextRun(start: 0, length: text.utf16.count, size: fontSize, bold: bold, color: color,
                            fontName: textLayout?.fontName, baseline: baseline, characterStyle: style)
    }

    func caretTextStyle(at offset: Int) -> SlideTextRun {
        let count = text.utf16.count
        guard count > 0 else { return baseTextStyle }
        let pos = min(max(0, offset), count)
        let source = text as NSString
        if pos > 0 && source.character(at: pos - 1) != 10 {
            return textSegments(in: (pos - 1)..<pos).first?.1 ?? baseTextStyle
        }
        if pos < count && source.character(at: pos) != 10 {
            return textSegments(in: pos..<(pos + 1)).first?.1 ?? baseTextStyle
        }
        if pos > 0 {
            return textSegments(in: (pos - 1)..<pos).first?.1 ?? baseTextStyle
        }
        return baseTextStyle
    }

    func formattingStyles(in ranges: [Range<Int>]) -> [SlideTextRun] {
        let bounds = ranges.isEmpty ? [0..<text.utf16.count] : ranges
        let styles = bounds.flatMap { range in textSegments(in: range).map { $0.1 ?? baseTextStyle } }
        return styles.isEmpty ? [baseTextStyle] : styles
    }

    mutating func stepFontSize(in ranges: [Range<Int>], increase: Bool) {
        let defaultSize = fontSize
        formatCharacters(in: ranges) { run in
            run.size = Self.steppedFontSize(run.size ?? defaultSize, increase: increase)
        }
    }

    mutating func clearCharacterFormatting(in ranges: [Range<Int>]) {
        let defaultSize = fontSize
        let hasBoxFont = textLayout?.fontName != nil
        if ranges.isEmpty {
            bold = false
            color = Palette.ink
            characterStyle = nil
            if var layout = textLayout {
                layout.fontName = nil
                textLayout = layout
            }
            textRuns = nil
            return
        }
        formatCharacters(in: ranges) { run in
            run.size = defaultSize
            run.bold = false
            run.color = Palette.ink
            run.fontName = nil
            run.usesSystemFont = hasBoxFont ? true : nil
            run.baseline = 0
            run.characterStyle = nil
        }
    }

    mutating func formatCharacters(in ranges: [Range<Int>], _ change: (inout SlideTextRun) -> Void) {
        let base = baseTextStyle
        if ranges.isEmpty {
            var updated = base
            change(&updated)
            fontSize = updated.size ?? fontSize
            bold = updated.bold
            color = updated.color
            if textLayout != nil || updated.fontName != nil {
                var layout = textLayout ?? .init()
                layout.fontName = updated.fontName
                textLayout = layout
            }
            var style = updated.characterStyle ?? .init()
            style.baseline = updated.baseline
            characterStyle = style == .init() ? nil : style
            if var runs = textRuns {
                for index in runs.indices { change(&runs[index]) }
                textRuns = runs
            }
            return
        }
        rewriteText(in: ranges) { value, existing in
            var style = existing ?? base
            change(&style)
            return (value, style)
        }
    }

    mutating func changeLetterCase(in ranges: [Range<Int>], uppercase: Bool) {
        let bounds = ranges.isEmpty ? [0..<text.utf16.count] : ranges
        rewriteText(in: bounds) { value, style in
            (uppercase ? value.uppercased() : value.lowercased(), style)
        }
    }

    private mutating func rewriteText(
        in ranges: [Range<Int>],
        _ change: (String, SlideTextRun?) -> (String, SlideTextRun?)
    ) {
        let length = text.utf16.count
        var result = ""
        var offset = 0
        var runs: [SlideTextRun] = []
        var cursor = 0
        func append(_ range: Range<Int>, changed: Bool) {
            for (piece, oldStyle) in textSegments(in: range) {
                let (value, style) = changed ? change(piece, oldStyle) : (piece, oldStyle)
                let count = value.utf16.count
                result += value
                if var run = style, count > 0 {
                    if let last = runs.indices.last, runs[last].end == offset, runs[last].matchesStyle(run) {
                        runs[last].length += count
                    } else {
                        run.start = offset
                        run.length = count
                        runs.append(run)
                    }
                }
                offset += count
            }
        }
        for range in ranges where range.lowerBound >= cursor && range.upperBound <= length {
            append(cursor..<range.lowerBound, changed: false)
            append(range, changed: true)
            cursor = range.upperBound
        }
        append(cursor..<length, changed: false)
        text = result
        textRuns = runs.isEmpty ? nil : runs
    }

    var paragraphStyles: [SlideParagraph] {
        let existing = textLayout?.paragraphs ?? []
        return text.components(separatedBy: "\n").indices.map { existing.indices.contains($0) ? existing[$0] : .init() }
    }

    func paragraphLineRanges() -> [(index: Int, range: Range<Int>, text: String)] {
        let lines = text.components(separatedBy: "\n")
        var offset = 0
        return lines.enumerated().map { index, line in
            let count = line.utf16.count
            let range = offset..<(offset + count)
            offset += count + 1
            return (index, range, line)
        }
    }

    func paragraphIndices(in ranges: [Range<Int>]) -> [Int] {
        let lines = text.components(separatedBy: "\n")
        guard !ranges.isEmpty else { return Array(lines.indices) }
        var offset = 0
        return lines.indices.filter { index in
            let start = offset
            offset += lines[index].utf16.count + 1
            return ranges.contains { range in
                range.isEmpty ? (start..<offset).contains(range.lowerBound) : range.overlaps(start..<offset)
            }
        }
    }

    mutating func formatParagraphs(in ranges: [Range<Int>], _ change: (Int, inout SlideParagraph) -> Void) {
        var layout = textLayout ?? .init()
        var paragraphs = paragraphStyles
        for index in paragraphIndices(in: ranges) { change(index, &paragraphs[index]) }
        layout.paragraphs = paragraphs
        textLayout = layout
    }

    private mutating func renumberAllLists() {
        guard var layout = textLayout, !layout.paragraphs.isEmpty else { return }
        var index = 0
        while index < layout.paragraphs.count {
            index = SlideParagraph.renumberList(around: index, in: &layout.paragraphs)
        }
        textLayout = layout
    }

    mutating func toggleList(in ranges: [Range<Int>], numbered: Bool) {
        let indices = paragraphIndices(in: ranges)
        let paragraphs = paragraphStyles
        let remove = indices.allSatisfy { paragraphs[$0].hasList(numbered: numbered) }
        let hanging = max(12, (fontSize * 1.25).rounded())
        formatParagraphs(in: ranges) { _, paragraph in
            if remove {
                paragraph.bullet = nil
                paragraph.level = nil
                paragraph.left = max(0, paragraph.left + min(0, paragraph.firstLine))
                paragraph.firstLine = max(0, paragraph.firstLine)
            } else {
                if paragraph.bullet == nil && paragraph.firstLine >= 0 {
                    paragraph.left = min(10_000, paragraph.left + hanging)
                    paragraph.firstLine = -hanging
                }
                if !paragraph.hasList(numbered: numbered) {
                    paragraph.bullet = numbered ? .numbered(1, "arabicPeriod") : .symbol("•")
                }
            }
        }
        renumberAllLists()
    }

    mutating func indentParagraphs(in ranges: [Range<Int>], increase: Bool, maxWidth: Double? = nil) {
        let limit = max(0, (maxWidth ?? width) - 50)
        let listStep = max(16.0, (fontSize * 1.25).rounded())
        let defaultHanging = max(12.0, (fontSize * 1.25).rounded())
        formatParagraphs(in: ranges) { _, paragraph in
            if let bullet = paragraph.bullet {
                let hanging = paragraph.firstLine < 0 ? -paragraph.firstLine : defaultHanging
                let baseOffset = max(0, paragraph.left - hanging)
                let currentLevel = paragraph.level ?? Int((baseOffset / listStep).rounded())
                let nextLevel = min(8, max(0, currentLevel + (increase ? 1 : -1)))
                guard nextLevel != currentLevel || (!increase && baseOffset > 0.5) else { return }
                let targetLeft = min(limit, max(hanging, hanging + Double(nextLevel) * listStep))
                paragraph.left = targetLeft
                paragraph.firstLine = -hanging
                paragraph.level = nextLevel == 0 ? nil : nextLevel
                switch bullet {
                case .symbol(let symbol) where Self.bulletSymbols.contains(symbol):
                    paragraph.bullet = .symbol(Self.bulletSymbols[nextLevel % Self.bulletSymbols.count])
                case .numbered(_, let rule):
                    paragraph.bullet = .numbered(1, rule)
                default:
                    break
                }
            } else {
                paragraph.left = min(limit, max(0, paragraph.left + (increase ? 16 : -16)))
            }
        }
        renumberAllLists()
    }

    /// PowerPoint behavior: pressing Return on an empty list item outdents nested levels or exits the list.
    mutating func handleEmptyListReturn(at caretOffset: Int) -> Bool {
        guard let line = paragraphLineRanges().first(where: {
            ($0.range.lowerBound...$0.range.upperBound).contains(caretOffset)
        }), line.text.isEmpty else { return false }
        let paragraphs = paragraphStyles
        guard paragraphs.indices.contains(line.index), paragraphs[line.index].bullet != nil else { return false }
        let paragraph = paragraphs[line.index]
        let nested = (paragraph.level ?? 0) > 0 || (paragraph.left + min(0, paragraph.firstLine)) > 2
        if nested {
            indentParagraphs(in: [caretOffset..<caretOffset], increase: false)
        } else {
            formatParagraphs(in: [caretOffset..<caretOffset]) { _, item in
                item.bullet = nil
                item.level = nil
                item.left = 0
                item.firstLine = 0
            }
            renumberAllLists()
        }
        return true
    }

    /// PowerPoint behavior: pressing Backspace at column 0 of a list item outdents or removes its bullet before merging lines.
    mutating func handleListBackspaceAtLineStart(at caretOffset: Int) -> Bool {
        guard let line = paragraphLineRanges().first(where: { $0.range.lowerBound == caretOffset }) else { return false }
        let paragraphs = paragraphStyles
        guard paragraphs.indices.contains(line.index), paragraphs[line.index].bullet != nil else { return false }
        let paragraph = paragraphs[line.index]
        let nested = (paragraph.level ?? 0) > 0 || (paragraph.left + min(0, paragraph.firstLine)) > 2
        if nested {
            indentParagraphs(in: [caretOffset..<caretOffset], increase: false)
        } else {
            formatParagraphs(in: [caretOffset..<caretOffset]) { _, item in
                item.bullet = nil
                item.level = nil
                item.left = max(0, item.left + min(0, item.firstLine))
                item.firstLine = max(0, item.firstLine)
            }
            renumberAllLists()
        }
        return true
    }

    /// PowerPoint behavior: typing "- ", "* ", "1. ", "1) ", or "(1) " at paragraph start converts the line into a list.
    mutating func applyAutoListPrefix(at caretOffset: Int) -> Int? {
        guard let line = paragraphLineRanges().first(where: {
            caretOffset > $0.range.lowerBound && caretOffset <= $0.range.upperBound
        }) else { return nil }
        let paragraphs = paragraphStyles
        guard paragraphs.indices.contains(line.index), paragraphs[line.index].bullet == nil else { return nil }
        let prefixLength = caretOffset - line.range.lowerBound
        guard (2...6).contains(prefixLength) else { return nil }
        let prefix = (text as NSString).substring(with: NSRange(location: line.range.lowerBound, length: prefixLength))
        guard prefix.hasSuffix(" ") else { return nil }
        let token = String(prefix.dropLast())
        let bullet: SlideParagraph.Bullet
        if ["-", "*", "•"].contains(token) {
            bullet = .symbol("•")
        } else if token.hasSuffix("."), let n = Int(token.dropLast()), (1...99).contains(n), String(n) + "." == token {
            bullet = .numbered(n, "arabicPeriod")
        } else if token.hasSuffix(")"), !token.hasPrefix("("), let n = Int(token.dropLast()), (1...99).contains(n), String(n) + ")" == token {
            bullet = .numbered(n, "arabicParenR")
        } else if token.hasPrefix("("), token.hasSuffix(")"), let n = Int(token.dropFirst().dropLast()), (1...99).contains(n), "(\(n))" == token {
            bullet = .numbered(n, "arabicParenBoth")
        } else {
            return nil
        }
        let hanging = max(12, (fontSize * 1.25).rounded())
        rewriteText(in: [line.range.lowerBound..<caretOffset]) { _, _ in ("", nil) }
        formatParagraphs(in: [line.range.lowerBound..<line.range.lowerBound]) { _, item in
            if item.firstLine >= 0 {
                item.left = min(10_000, item.left + hanging)
                item.firstLine = -hanging
            }
            item.bullet = bullet
        }
        renumberAllLists()
        return line.range.lowerBound
    }

    func textSegments(in bounds: Range<Int>) -> [(String, SlideTextRun?)] {
        let source = text as NSString
        let runs = textRuns ?? []
        guard !bounds.isEmpty else { return [] }
        var result: [(String, SlideTextRun?)] = []
        var offset = bounds.lowerBound
        func append(_ range: Range<Int>, _ style: SlideTextRun?) {
            if !range.isEmpty {
                result.append((source.substring(with: NSRange(location: range.lowerBound, length: range.count)), style))
            }
        }
        for run in runs where run.end > bounds.lowerBound && run.start < bounds.upperBound {
            let start = max(offset, run.start)
            let end = min(run.end, bounds.upperBound)
            if start > offset { append(offset..<start, nil) }
            if end > start { append(start..<end, run) }
            offset = max(offset, end)
        }
        if offset < bounds.upperBound { append(offset..<bounds.upperBound, nil) }
        return result
    }

    mutating func remapTextRuns(to value: String, insertedStyle: SlideTextRun? = nil) {
        guard text != value else { return }
        let hasExistingRuns = textRuns?.isEmpty == false
        guard hasExistingRuns || insertedStyle != nil else { return }
        let old = Array(text)
        let new = Array(value)
        let prefixCount = zip(old, new).prefix { $0.0 == $0.1 }.count
        let suffixCount = zip(old.reversed(), new.reversed()).prefix(min(old.count, new.count) - prefixCount)
            .prefix { $0.0 == $0.1 }.count
        let start = String(old.prefix(prefixCount)).utf16.count
        let suffix = String(old.suffix(suffixCount)).utf16.count
        let oldEnd = text.utf16.count - suffix
        let newEnd = value.utf16.count - suffix
        let delta = newEnd - oldEnd
        let base = baseTextStyle
        let existing = textRuns ?? []
        if !hasExistingRuns {
            if let insertedStyle, newEnd > start, !insertedStyle.matchesStyle(base) {
                var run = insertedStyle
                run.start = start
                run.length = newEnd - start
                self.textRuns = [run]
            }
            return
        }
        let anchor = (oldEnd == start ? existing.last(where: { $0.start < start && $0.end >= start }) : nil)
            ?? existing.first(where: { $0.start <= start && $0.end > start })
        var result: [SlideTextRun] = []
        func append(_ style: SlideTextRun, _ start: Int, _ end: Int) {
            guard end > start else { return }
            if let last = result.indices.last, result[last].end == start, result[last].matchesStyle(style) {
                result[last].length += end - start
            } else {
                var run = style
                run.start = start
                run.length = end - start
                result.append(run)
            }
        }
        for run in existing where run.start < start { append(run, run.start, min(run.end, start)) }
        if let insertedStyle, newEnd > start {
            if !insertedStyle.matchesStyle(base) { append(insertedStyle, start, newEnd) }
        } else if let anchor {
            append(anchor, start, newEnd)
        }
        for run in existing where run.end > oldEnd { append(run, max(run.start, oldEnd) + delta, run.end + delta) }
        self.textRuns = result.isEmpty ? nil : result
    }

    var validTextRuns: Bool {
        var offset = 0
        let count = text.utf16.count
        for run in textRuns ?? [] {
            guard run.start >= offset, run.start <= count, run.length > 0, run.length <= count - run.start,
                  run.size.map({ (8...200).contains($0) }) ?? true,
                  (-1...1).contains(run.baseline), run.characterStyle?.isValid != false,
                  run.color.utf8.count == 6, Int(run.color, radix: 16) != nil else { return false }
            offset = run.end
        }
        return true
    }
}
