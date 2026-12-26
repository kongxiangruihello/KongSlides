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

struct RichTextClipboardFragment: Codable, Equatable {
    static let pasteboardTypeName = "com.kongslides.clipboard.richtext"
    var text: String
    var runs: [SlideTextRun]
    var paragraphs: [SlideParagraph]
}

struct DeckReplaceSummary: Equatable {
    var count = 0
    var firstSlideID: UUID?
    var firstObjectID: UUID?
    var firstTableCellID: String?
    var firstRange: Range<Int>?
}

extension SlideObject {
    func extractRichFragment(in range: Range<Int>) -> RichTextClipboardFragment {
        let total = text.utf16.count
        let lower = min(max(0, range.lowerBound), total)
        let upper = min(max(lower, range.upperBound), total)
        let clamped = lower..<upper
        let subtext = (text as NSString).substring(with: NSRange(location: clamped.lowerBound, length: clamped.count))
        let base = baseTextStyle
        var extractedRuns: [SlideTextRun] = []
        var offset = 0
        for (piece, maybeRun) in textSegments(in: clamped) {
            let len = piece.utf16.count
            guard len > 0 else { continue }
            var resolved = maybeRun ?? base
            resolved.size = resolved.size ?? fontSize
            if resolved.fontName == nil && resolved.usesSystemFont == nil {
                resolved.usesSystemFont = true
            }
            if let last = extractedRuns.indices.last,
               extractedRuns[last].end == offset,
               extractedRuns[last].matchesStyle(resolved) {
                extractedRuns[last].length += len
            } else {
                resolved.start = offset
                resolved.length = len
                extractedRuns.append(resolved)
            }
            offset += len
        }
        let lines = paragraphLineRanges()
        let styles = paragraphStyles
        let startPara = lines.firstIndex(where: { clamped.lowerBound <= $0.range.upperBound }) ?? max(0, styles.count - 1)
        let sliceLines = subtext.components(separatedBy: "\n")
        let extractedParagraphs: [SlideParagraph] = sliceLines.indices.map { idx in
            let sourceIndex = min(max(0, startPara + idx), max(0, styles.count - 1))
            return styles.indices.contains(sourceIndex) ? styles[sourceIndex] : .init()
        }
        return RichTextClipboardFragment(text: subtext, runs: extractedRuns, paragraphs: extractedParagraphs)
    }

    @discardableResult
    mutating func insertingRichFragment(_ fragment: RichTextClipboardFragment, replacing range: Range<Int>) -> Int {
        let total = text.utf16.count
        let lower = min(max(0, range.lowerBound), total)
        let upper = min(max(lower, range.upperBound), total)
        let clamped = lower..<upper
        let oldLines = paragraphLineRanges()
        let oldParagraphs = paragraphStyles
        let wasEmpty = text.isEmpty
        let startPara = oldLines.firstIndex(where: { clamped.lowerBound <= $0.range.upperBound }) ?? max(0, oldParagraphs.count - 1)
        let endPara = oldLines.firstIndex(where: { clamped.upperBound <= $0.range.upperBound }) ?? max(0, oldParagraphs.count - 1)
        let atStartOfPara = oldLines.indices.contains(startPara) && oldLines[startPara].range.lowerBound == clamped.lowerBound
        let atEndOfPara = oldLines.indices.contains(endPara) && oldLines[endPara].range.upperBound == clamped.upperBound

        let base = baseTextStyle
        var builtText = ""
        var builtRuns: [SlideTextRun] = []
        var cursor = 0

        func sanitize(_ style: SlideTextRun) -> SlideTextRun {
            var clean = style
            if let size = clean.size {
                clean.size = min(200, max(8, size))
            }
            clean.baseline = min(1, max(-1, clean.baseline))
            if clean.color.utf8.count != 6 || Int(clean.color, radix: 16) == nil {
                clean.color = base.color
            }
            if var charStyle = clean.characterStyle {
                charStyle.baseline = min(1, max(-1, charStyle.baseline))
                charStyle.spacing = min(40, max(-40, charStyle.spacing))
                if let hl = charStyle.highlight, (hl.utf8.count != 6 || Int(hl, radix: 16) == nil) {
                    charStyle.highlight = nil
                }
                clean.characterStyle = charStyle == .init() ? nil : charStyle
            }
            if base.fontName == nil && clean.fontName == nil {
                clean.usesSystemFont = nil
            }
            return clean
        }

        func appendPiece(_ piece: String, style: SlideTextRun?) {
            let len = piece.utf16.count
            guard len > 0 else { return }
            builtText += piece
            if let raw = style {
                var clean = sanitize(raw)
                if !clean.matchesStyle(base) {
                    if let last = builtRuns.indices.last,
                       builtRuns[last].end == cursor,
                       builtRuns[last].matchesStyle(clean) {
                        builtRuns[last].length += len
                    } else {
                        clean.start = cursor
                        clean.length = len
                        builtRuns.append(clean)
                    }
                }
            }
            cursor += len
        }

        for (piece, style) in textSegments(in: 0..<clamped.lowerBound) {
            appendPiece(piece, style: style)
        }

        let fragNS = fragment.text as NSString
        let fragTotal = fragNS.length
        var fragOffset = 0
        let sortedRuns = fragment.runs.sorted { $0.start < $1.start }
        for run in sortedRuns where run.length > 0 && run.end > 0 && run.start < fragTotal {
            let s = max(fragOffset, run.start)
            let e = min(fragTotal, run.end)
            if s > fragOffset {
                appendPiece(fragNS.substring(with: NSRange(location: fragOffset, length: s - fragOffset)), style: nil)
            }
            if e > s {
                appendPiece(fragNS.substring(with: NSRange(location: s, length: e - s)), style: run)
            }
            fragOffset = max(fragOffset, e)
        }
        if fragOffset < fragTotal {
            appendPiece(fragNS.substring(with: NSRange(location: fragOffset, length: fragTotal - fragOffset)), style: nil)
        }

        for (piece, style) in textSegments(in: clamped.upperBound..<total) {
            appendPiece(piece, style: style)
        }

        text = builtText
        textRuns = builtRuns.isEmpty ? nil : builtRuns

        let fragLines = fragment.text.components(separatedBy: "\n")
        let k = fragLines.count
        var mergedParagraphs: [SlideParagraph] = []
        if startPara > 0 {
            mergedParagraphs.append(contentsOf: oldParagraphs.prefix(startPara))
        }
        func fragParagraph(_ idx: Int) -> SlideParagraph {
            fragment.paragraphs.indices.contains(idx) ? fragment.paragraphs[idx] : .init()
        }
        if k == 1 {
            let chosen = (wasEmpty && !fragment.paragraphs.isEmpty) ? fragParagraph(0) :
                (oldParagraphs.indices.contains(startPara) ? oldParagraphs[startPara] : .init())
            mergedParagraphs.append(chosen)
        } else {
            let firstPara = (wasEmpty || atStartOfPara) ? fragParagraph(0) :
                (oldParagraphs.indices.contains(startPara) ? oldParagraphs[startPara] : fragParagraph(0))
            mergedParagraphs.append(firstPara)
            if k > 2 {
                for mid in 1..<(k - 1) {
                    mergedParagraphs.append(fragParagraph(mid))
                }
            }
            let endExisting = oldParagraphs.indices.contains(endPara) ? oldParagraphs[endPara] : .init()
            let lastPara = (wasEmpty || atEndOfPara || endExisting == .init()) ? fragParagraph(k - 1) : endExisting
            mergedParagraphs.append(lastPara)
        }
        if endPara + 1 < oldParagraphs.count {
            mergedParagraphs.append(contentsOf: oldParagraphs[(endPara + 1)...])
        }

        let expectedLineCount = text.components(separatedBy: "\n").count
        if mergedParagraphs.count < expectedLineCount {
            mergedParagraphs.append(contentsOf: repeatElement(SlideParagraph(), count: expectedLineCount - mergedParagraphs.count))
        } else if mergedParagraphs.count > expectedLineCount {
            mergedParagraphs = Array(mergedParagraphs.prefix(expectedLineCount))
        }

        if textLayout != nil || mergedParagraphs.contains(where: { $0 != .init() }) {
            var layout = textLayout ?? .init()
            layout.paragraphs = mergedParagraphs
            textLayout = layout
            renumberAllLists()
        }
        return clamped.lowerBound + fragTotal
    }

    mutating func replaceOccurrences(of query: String, with replacement: String, firstOnly: Bool = false) -> (count: Int, firstRange: Range<Int>?) {
        guard !query.isEmpty, !text.isEmpty else { return (0, nil) }
        let source = text as NSString
        let total = source.length
        var matches: [Range<Int>] = []
        var searchStart = 0
        while searchStart < total {
            let found = source.range(of: query, options: [.caseInsensitive],
                                     range: NSRange(location: searchStart, length: total - searchStart),
                                     locale: .current)
            guard found.location != NSNotFound, found.length > 0 else { break }
            matches.append(found.location..<NSMaxRange(found))
            if firstOnly { break }
            searchStart = NSMaxRange(found)
        }
        guard !matches.isEmpty else { return (0, nil) }

        let oldLineCount = text.components(separatedBy: "\n").count
        var result = ""
        var runs: [SlideTextRun] = []
        var offset = 0
        var cursor = 0
        var firstReplacedRange: Range<Int>?

        func appendSegment(_ piece: String, style: SlideTextRun?) {
            let len = piece.utf16.count
            guard len > 0 else { return }
            result += piece
            if var run = style {
                if let last = runs.indices.last, runs[last].end == offset, runs[last].matchesStyle(run) {
                    runs[last].length += len
                } else {
                    run.start = offset
                    run.length = len
                    runs.append(run)
                }
            }
            offset += len
        }

        for match in matches {
            for (piece, style) in textSegments(in: cursor..<match.lowerBound) {
                appendSegment(piece, style: style)
            }
            let leadStyle = textSegments(in: match).first?.1
            let repStart = offset
            appendSegment(replacement, style: leadStyle)
            if firstReplacedRange == nil {
                firstReplacedRange = repStart..<offset
            }
            cursor = match.upperBound
        }
        for (piece, style) in textSegments(in: cursor..<total) {
            appendSegment(piece, style: style)
        }

        text = result
        textRuns = runs.isEmpty ? nil : runs
        let newLineCount = text.components(separatedBy: "\n").count
        if newLineCount != oldLineCount, var layout = textLayout, !layout.paragraphs.isEmpty {
            layout.paragraphs = paragraphStyles
            textLayout = layout
            renumberAllLists()
        }
        return (matches.count, firstReplacedRange)
    }
}

extension Deck {
    mutating func replaceOccurrences(
        of query: String,
        with replacement: String,
        onSlide slideID: UUID? = nil,
        firstOnly: Bool = false,
        targetObjectID: UUID? = nil,
        targetCellID: String? = nil
    ) -> DeckReplaceSummary {
        var summary = DeckReplaceSummary()
        guard !query.isEmpty else { return summary }

        func record(slide: UUID, object: UUID?, cell: String?, range: Range<Int>?, added: Int) {
            guard added > 0 else { return }
            if summary.count == 0 {
                summary.firstSlideID = slide
                summary.firstObjectID = object
                summary.firstTableCellID = cell
                summary.firstRange = range
            }
            summary.count += added
        }

        for sIdx in slides.indices {
            if let slideID, slides[sIdx].id != slideID { continue }
            let currentSlideID = slides[sIdx].id
            for oIdx in slides[sIdx].objects.indices {
                let obj = slides[sIdx].objects[oIdx]
                if obj.isLocked || obj.decorationSource != nil || obj.sourcePreview == true { continue }
                if let targetObjectID, obj.id != targetObjectID { continue }

                switch obj.kind {
                case .text:
                    guard targetCellID == nil else { continue }
                    var edited = obj
                    let outcome = edited.replaceOccurrences(of: query, with: replacement, firstOnly: firstOnly)
                    if outcome.count > 0 {
                        slides[sIdx].objects[oIdx] = edited
                        record(slide: currentSlideID, object: obj.id, cell: nil, range: outcome.firstRange, added: outcome.count)
                        if firstOnly { return summary }
                    }
                case .rectangle:
                    guard targetCellID == nil, obj.hasShapeText == true, !obj.text.isEmpty else { continue }
                    var renderObj = obj.asTextRenderObject
                    let outcome = renderObj.replaceOccurrences(of: query, with: replacement, firstOnly: firstOnly)
                    if outcome.count > 0 {
                        var updated = obj
                        updated.syncFromTextRenderObject(renderObj)
                        slides[sIdx].objects[oIdx] = updated
                        record(slide: currentSlideID, object: obj.id, cell: nil, range: outcome.firstRange, added: outcome.count)
                        if firstOnly { return summary }
                    }
                case .table:
                    guard var table = obj.table else { continue }
                    var tableChanged = false
                    for cIdx in table.cells.indices {
                        if let targetCellID, table.cells[cIdx].id != targetCellID { continue }
                        var cellObj = table.cells[cIdx].textObject
                        let outcome = cellObj.replaceOccurrences(of: query, with: replacement, firstOnly: firstOnly)
                        if outcome.count > 0 {
                            table.cells[cIdx].applyTextObject(cellObj)
                            tableChanged = true
                            record(slide: currentSlideID, object: obj.id, cell: table.cells[cIdx].id, range: outcome.firstRange, added: outcome.count)
                            if firstOnly {
                                slides[sIdx].objects[oIdx].table = table
                                return summary
                            }
                        }
                    }
                    if tableChanged {
                        slides[sIdx].objects[oIdx].table = table
                    }
                case .image, .connector:
                    break
                }
            }

            if targetObjectID == nil && targetCellID == nil && !slides[sIdx].speakerNotes.isEmpty {
                let notesSource = slides[sIdx].speakerNotes as NSString
                let total = notesSource.length
                var searchStart = 0
                var rebuilt = ""
                var cursor = 0
                var matches = 0
                while searchStart < total {
                    let found = notesSource.range(of: query, options: [.caseInsensitive],
                                                  range: NSRange(location: searchStart, length: total - searchStart),
                                                  locale: .current)
                    guard found.location != NSNotFound, found.length > 0 else { break }
                    rebuilt += notesSource.substring(with: NSRange(location: cursor, length: found.location - cursor))
                    rebuilt += replacement
                    cursor = NSMaxRange(found)
                    matches += 1
                    if firstOnly { break }
                    searchStart = cursor
                }
                if matches > 0 {
                    rebuilt += notesSource.substring(with: NSRange(location: cursor, length: total - cursor))
                    slides[sIdx].speakerNotes = rebuilt
                    record(slide: currentSlideID, object: nil, cell: nil, range: nil, added: matches)
                    if firstOnly { return summary }
                }
            }
        }
        return summary
    }
}
