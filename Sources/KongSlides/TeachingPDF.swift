import AppKit
import CoreText

enum TeachingPDF {
    enum Format: Equatable, CaseIterable {
        case teacher
        case studentOne
        case studentTwo
        case studentThree
        case studentFour
        case studentSix

        static let studentFormats: [Self] = [.studentOne, .studentTwo, .studentThree, .studentFour, .studentSix]

        var label: String {
            switch self {
            case .teacher: "教师讲稿"
            case .studentOne: "学生配布稿-每页1张"
            case .studentTwo: "学生配布稿-每页2张"
            case .studentThree: "学生配布稿-每页3张"
            case .studentFour: "学生配布稿-每页4张"
            case .studentSix: "学生配布稿-每页6张"
            }
        }

        var shortTitle: String {
            switch self {
            case .teacher: "教师讲稿"
            case .studentOne: "每页 1 张"
            case .studentTwo: "每页 2 张"
            case .studentThree: "每页 3 张"
            case .studentFour: "每页 4 张"
            case .studentSix: "每页 6 张"
            }
        }

        var slidesPerPage: Int {
            switch self {
            case .teacher, .studentOne: return 1
            case .studentTwo: return 2
            case .studentThree: return 3
            case .studentFour: return 4
            case .studentSix: return 6
            }
        }
    }

    private static let paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
    private static let margin = 42.0
    private static let bodyColor = NSColor(srgbRed: 0.14, green: 0.17, blue: 0.22, alpha: 1)
    private static let ruleColor = NSColor(srgbRed: 0.79, green: 0.81, blue: 0.85, alpha: 1)

    static func write(_ deck: Deck, format: Format, includeBackups: Bool = false,
                      sourcePageNumbers: [UUID: Int] = [:], includeTeacherContent: Bool = false, to url: URL) throws {
        let numbers = sourcePageNumbers.isEmpty
            ? Dictionary(uniqueKeysWithValues: deck.slides.enumerated().map { ($0.element.id, $0.offset + 1) })
            : sourcePageNumbers
        let input = format == .teacher ? deck
            : deck.studentCopy(hideTeacherContent: !includeTeacherContent, includeBackups: includeBackups)
        let pages = try input.pagesForPDF(includeBackups: format == .teacher || includeBackups).map {
            (offset: (numbers[$0.element.id] ?? $0.offset + 1) - 1, element: $0.element)
        }
        guard let output = CFDataCreateMutable(nil, 0),
              let consumer = CGDataConsumer(data: output) else { throw CocoaError(.fileWriteUnknown) }
        var page = paper
        guard let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        do {
            switch format {
            case .teacher:
                try teacher(deck, in: context)
            case .studentOne:
                studentSingle(pages, images: deck.images, canvas: deck.pageCanvas, in: context)
            case .studentTwo, .studentThree:
                student(pages, images: deck.images, canvas: deck.pageCanvas, perPage: format.slidesPerPage, in: context)
            case .studentFour:
                studentGrid(pages, images: deck.images, canvas: deck.pageCanvas, rows: 2, columns: 2, in: context)
            case .studentSix:
                studentGrid(pages, images: deck.images, canvas: deck.pageCanvas, rows: 3, columns: 2, in: context)
            }
        } catch {
            context.closePDF()
            throw error
        }
        context.closePDF()
        try (output as Data).write(to: url, options: .atomic)
    }

    static func writeDualHandouts(
        _ deck: Deck,
        studentFormat: Format = .studentThree,
        includeBackups: Bool = false,
        in folder: URL,
        baseName: String
    ) throws -> (student: URL, teacher: URL) {
        let disallowed = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let clean = String(baseName.components(separatedBy: disallowed).joined(separator: "-").prefix(48))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let stem = clean.isEmpty ? "课件" : clean
        let resolvedStudent = studentFormat == .teacher ? .studentThree : studentFormat
        let studentURL = folder.appendingPathComponent("\(stem)-学生版讲义.pdf")
        let teacherURL = folder.appendingPathComponent("\(stem)-教师讲稿版.pdf")
        try write(deck, format: resolvedStudent, includeBackups: includeBackups, includeTeacherContent: false, to: studentURL)
        try write(deck, format: .teacher, includeBackups: true, includeTeacherContent: true, to: teacherURL)
        return (studentURL, teacherURL)
    }

    static func chapterPackage(_ deck: Deck, title: String, in folder: URL, includeEditable: Bool = false) throws -> URL {
        let disallowed = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let safeTitle = String(title.components(separatedBy: disallowed).joined(separator: "-").prefix(40))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let base = safeTitle.isEmpty ? "课堂资料" : safeTitle
        let files = FileManager.default
        let temporary = folder.appendingPathComponent(".KongSlides-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: temporary) }
        try SlideDrawing.pdf(deck, includeBackups: false,
                             to: temporary.appendingPathComponent(base + "-投影.pdf"))
        try write(deck, format: .teacher, to: temporary.appendingPathComponent(base + "-教师讲稿.pdf"))
        try write(deck, format: .studentThree, to: temporary.appendingPathComponent(base + "-学生配布稿.pdf"))
        if includeEditable {
            try SlidesDocument(deck: deck).writeNative(to: temporary.appendingPathComponent(base + ".kongslides"))
            try Data(SlideReviewRow.exportTSV(deck).utf8)
                .write(to: temporary.appendingPathComponent(base + "-导入问题.tsv"), options: .atomic)
        }
        var number = 1
        while number <= 100 {
            let suffix = number == 1 ? "" : "-\(number)"
            let destination = folder.appendingPathComponent(base + "-授课资料" + suffix, isDirectory: true)
            do {
                try files.moveItem(at: temporary, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func teacher(_ deck: Deck, in context: CGContext) throws {
        var pages = 0
        for (index, slide) in deck.slides.enumerated() {
            let body = slide.speakerNotes.isEmpty ? "本页暂无讲稿" : slide.speakerNotes
            let notesString = [(slide.teachingCue.map { "【\($0.rawValue)】" } ?? ""), body,
                               slide.citation?.handoutText ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            paragraph.paragraphSpacing = 5
            let noteText = NSAttributedString(string: notesString, attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: bodyColor, .paragraphStyle: paragraph
            ])
            let typesetter = CTFramesetterCreateWithAttributedString(noteText as CFAttributedString)
            var offset = 0
            repeat {
                let first = offset == 0
                pages += 1
                context.beginPDFPage(nil)
                heading("教师讲稿", detail: "幻灯片 \(index + 1) · \(slide.title)" + (slide.isBackup ? " · 备用页" : "") + (first ? "" : " · 续页"),
                        page: pages, in: context)
                if first {
                    thumbnail(slide, images: deck.images, in: CGRect(x: margin, y: 554, width: 340, height: 192),
                              canvas: deck.pageCanvas, context: context)
                    label("逐字讲稿", at: CGPoint(x: margin, y: 528), fontSize: 13, bold: true, in: context)
                }
                let frame = CGRect(x: margin, y: 52, width: paper.width - 2 * margin, height: first ? 458 : 700)
                let laidOut = CTFramesetterCreateFrame(typesetter, CFRange(location: offset, length: 0),
                                                       CGPath(rect: frame, transform: nil), nil)
                let visible = CTFrameGetVisibleStringRange(laidOut)
                drawNotes(laidOut, inside: frame, in: context)
                context.endPDFPage()
                guard visible.location == offset, visible.length > 0 else { throw CocoaError(.fileWriteUnknown) }
                offset += visible.length
            } while offset < noteText.length
        }
    }

    private static func drawNotes(_ frame: CTFrame, inside bounds: CGRect, in context: CGContext) {
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return }
        var positions = Array(repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &positions)
        context.saveGState()
        context.clip(to: bounds)
        context.textMatrix = .identity
        for (line, position) in zip(lines, positions) {
            context.textPosition = CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }

    private static func student(_ pages: [(offset: Int, element: Slide)], images: [UUID: Data], canvas: SlideCanvas,
                                perPage: Int, in context: CGContext) {
        let rowHeight = 710.0 / Double(perPage)
        for first in stride(from: 0, to: pages.count, by: perPage) {
            let chunk = pages[first..<min(first + perPage, pages.count)]
            let labels = chunk.map { String($0.offset + 1) }.joined(separator: "、")
            context.beginPDFPage(nil)
            heading("学生配布稿", detail: "幻灯片 \(labels)", page: first / perPage + 1, in: context)
            for (position, page) in chunk.enumerated() {
                let top = 752 - Double(position) * rowHeight
                let width = 309.0
                let height = min(180, rowHeight - 42)
                let bottom = top - 26 - height
                label("幻灯片 \(page.offset + 1)", at: CGPoint(x: margin, y: top - 14),
                      fontSize: 11, bold: true, in: context)
                thumbnail(page.element, images: images, in: CGRect(x: margin, y: bottom, width: width, height: height),
                          canvas: canvas, context: context)
                let left = margin + width + 18
                let citation = page.element.citation?.handoutText ?? ""
                if !citation.isEmpty {
                    let text = NSMutableParagraphStyle()
                    text.lineSpacing = 2
                    let formatted = NSAttributedString(string: citation, attributes: [
                        .font: NSFont.systemFont(ofSize: 9), .foregroundColor: bodyColor, .paragraphStyle: text
                    ])
                    let area = CGRect(x: left, y: top - 115, width: paper.width - margin - left, height: 94)
                    let framesetter = CTFramesetterCreateWithAttributedString(formatted as CFAttributedString)
                    let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0),
                                                         CGPath(rect: area, transform: nil), nil)
                    drawNotes(frame, inside: area, in: context)
                }
                label(citation.isEmpty ? "课堂笔记" : "史料与出处", at: CGPoint(x: left, y: top - 14),
                      fontSize: 11, bold: true, in: context)
                for row in (citation.isEmpty ? 1 : 5)...7 {
                    let y = top - 28 - Double(row) * 21
                    line(from: CGPoint(x: left, y: y), to: CGPoint(x: paper.width - margin, y: y), in: context)
                }
                let separator = top - rowHeight + 10
                line(from: CGPoint(x: margin, y: separator),
                     to: CGPoint(x: paper.width - margin, y: separator), in: context)
            }
            context.endPDFPage()
        }
    }

    private static func studentSingle(_ pages: [(offset: Int, element: Slide)], images: [UUID: Data],
                                      canvas: SlideCanvas, in context: CGContext) {
        let contentWidth = paper.width - 2 * margin
        for (pageIdx, page) in pages.enumerated() {
            context.beginPDFPage(nil)
            heading("学生配布稿", detail: "幻灯片 \(page.offset + 1) · \(page.element.title)", page: pageIdx + 1, in: context)
            let thumbBounds = CGRect(x: margin, y: 454, width: contentWidth, height: 290)
            thumbnail(page.element, images: images, in: thumbBounds, canvas: canvas, context: context)
            var notesTop = 428.0
            let citation = page.element.citation?.handoutText ?? ""
            if !citation.isEmpty {
                label("史料与出处", at: CGPoint(x: margin, y: notesTop), fontSize: 11, bold: true, in: context)
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 3
                let formatted = NSAttributedString(string: citation, attributes: [
                    .font: NSFont.systemFont(ofSize: 10), .foregroundColor: bodyColor, .paragraphStyle: style
                ])
                let area = CGRect(x: margin, y: notesTop - 76, width: contentWidth, height: 68)
                let framesetter = CTFramesetterCreateWithAttributedString(formatted as CFAttributedString)
                let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0),
                                                     CGPath(rect: area, transform: nil), nil)
                drawNotes(frame, inside: area, in: context)
                notesTop -= 92
            }
            label("课堂笔记", at: CGPoint(x: margin, y: notesTop), fontSize: 11, bold: true, in: context)
            var y = notesTop - 24
            while y >= 62 {
                line(from: CGPoint(x: margin, y: y), to: CGPoint(x: paper.width - margin, y: y), in: context)
                y -= 24
            }
            context.endPDFPage()
        }
    }

    private static func studentGrid(_ pages: [(offset: Int, element: Slide)], images: [UUID: Data],
                                    canvas: SlideCanvas, rows: Int, columns: Int, in context: CGContext) {
        let perPage = max(1, rows * columns)
        let colGap = 18.0
        let rowGap = 14.0
        let usableWidth = paper.width - 2 * margin
        let usableHeight = 696.0
        let cellWidth = (usableWidth - Double(columns - 1) * colGap) / Double(columns)
        let cellHeight = (usableHeight - Double(rows - 1) * rowGap) / Double(rows)
        let noteLines = rows == 2 ? 3 : 2

        for first in stride(from: 0, to: pages.count, by: perPage) {
            let chunk = Array(pages[first..<min(first + perPage, pages.count)])
            let labels = chunk.map { String($0.offset + 1) }.joined(separator: "、")
            context.beginPDFPage(nil)
            heading("学生配布稿", detail: "幻灯片 \(labels)", page: first / perPage + 1, in: context)
            for (slot, page) in chunk.enumerated() {
                let row = slot / columns
                let col = slot % columns
                let x = margin + Double(col) * (cellWidth + colGap)
                let top = 750 - Double(row) * (cellHeight + rowGap)
                label("幻灯片 \(page.offset + 1) · \(String(page.element.title.prefix(16)))",
                      at: CGPoint(x: x, y: top - 13), fontSize: 9.5, bold: true, in: context)
                let notesReserve = Double(noteLines) * 18.0 + 10.0
                let thumbHeight = max(64, cellHeight - 22 - notesReserve)
                let thumbRect = CGRect(x: x, y: top - 20 - thumbHeight, width: cellWidth, height: thumbHeight)
                thumbnail(page.element, images: images, in: thumbRect, canvas: canvas, context: context)
                for lineIdx in 1...noteLines {
                    let y = thumbRect.minY - Double(lineIdx) * 17.0
                    if y >= 52 {
                        line(from: CGPoint(x: x, y: y), to: CGPoint(x: x + cellWidth, y: y), in: context)
                    }
                }
            }
            context.endPDFPage()
        }
    }

    private static func heading(_ title: String, detail: String, page: Int, in context: CGContext) {
        label(title, at: CGPoint(x: margin, y: 801), fontSize: 19, bold: true, in: context)
        label(detail, at: CGPoint(x: margin, y: 776), fontSize: 11, bold: false, in: context)
        line(from: CGPoint(x: margin, y: 764), to: CGPoint(x: paper.width - margin, y: 764), in: context)
        label("KongSlides  ·  \(page)", at: CGPoint(x: margin, y: 30),
              fontSize: 10, bold: false, in: context)
    }

    private static func thumbnail(_ slide: Slide, images: [UUID: Data], in bounds: CGRect,
                                  canvas: SlideCanvas, context: CGContext) {
        let scale = min(bounds.width / canvas.width, bounds.height / canvas.height)
        let frame = CGRect(x: bounds.minX, y: bounds.maxY - canvas.height * scale,
                           width: canvas.width * scale, height: canvas.height * scale)
        context.saveGState()
        context.clip(to: frame)
        context.translateBy(x: frame.minX, y: frame.minY)
        context.scaleBy(x: scale, y: scale)
        SlideDrawing.draw(slide, images: images, in: context, canvas: canvas)
        context.restoreGState()
        context.setStrokeColor(ruleColor.cgColor)
        context.setLineWidth(0.5)
        context.stroke(frame)
    }

    private static func label(_ text: String, at point: CGPoint, fontSize: CGFloat, bold: Bool, in context: CGContext) {
        let font = bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: bodyColor
        ]) as CFAttributedString)
        context.textMatrix = .identity
        context.textPosition = point
        CTLineDraw(line, context)
    }

    private static func line(from start: CGPoint, to end: CGPoint, in context: CGContext) {
        context.setStrokeColor(ruleColor.cgColor)
        context.setLineWidth(0.6)
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
    }
}
