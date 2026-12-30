import Foundation

enum Palette {
    static let ink = "23253A"
    static let paper = "F8F5EE"
    static let indigo = "5045A8"

    static func isDarkFill(_ hex: String) -> Bool {
        guard hex.utf8.count == 6, let rgb = Int(hex, radix: 16) else { return false }
        let r = Double((rgb >> 16) & 255) / 255.0
        let g = Double((rgb >> 8) & 255) / 255.0
        let b = Double(rgb & 255) / 255.0
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance < 0.52
    }
}

struct SlideTextLayout: Codable, Equatable {
    enum AutoFit: String, Codable, CaseIterable {
        case grow
        case shrink
        case fixed = "none"
    }

    struct Insets: Codable, Equatable {
        var left = 0.0
        var top = 0.0
        var right = 0.0
        var bottom = 0.0
    }

    var fontName: String?
    var insets = Insets()
    var paragraphs: [SlideParagraph] = []
    var anchor: String?
    var noWrap: Bool?
    var westernFont: String?
    var autoFit: AutoFit?

    var isValid: Bool {
        let edges = [insets.left, insets.top, insets.right, insets.bottom]
        return (anchor == nil || ["t", "ctr", "b"].contains(anchor ?? "")) && edges.allSatisfy { (0...5000).contains($0) } && paragraphs.allSatisfy {
            (0...8).contains($0.level ?? 0) && (0...10000).contains($0.right ?? 0) &&
            (0...1000).contains($0.before) && (0...1000).contains($0.after) &&
                (0...10_000).contains($0.left) && (-10_000...10_000).contains($0.firstLine) &&
                ($0.lineMultiple.map { (0.1...10).contains($0) } ?? true) &&
                ($0.tabInterval.map { (1...1000).contains($0) } ?? true) &&
                ($0.lineHeight.map { (1...1000).contains($0) } ?? true)
        }
    }
}

struct SlideParagraph: Codable, Equatable {
    static let numbering = Set(["arabicPeriod","arabicPlain","arabicParenR","arabicParenBoth",
        "ea1ChsPeriod","ea1ChsPlain","ea1ChtPeriod","ea1ChtPlain"] +
        ["alphaUc","alphaLc","romanUc","romanLc"].flatMap { base in
            ["Period","ParenR","ParenBoth"].map { base + $0 }
        })
    enum Alignment: String, Codable, CaseIterable { case left, center, right, justified, distributed }

    enum Bullet: Codable, Equatable {
        case symbol(String)
        case numbered(Int, String)

        var marker: String {
            switch self {
            case .symbol(let sign): return sign
            case .numbered(let number, "arabicParenR"): return "\(number))"
            case .numbered(let number, "arabicParenBoth"): return "(\(number))"
            case .numbered(let number, let rule):
                let n = max(1, min(32767, number))
                var stem = String(n)
                if rule.hasPrefix("alpha") {
                    var value = n
                    stem = ""
                    while value > 0 {
                        value -= 1
                        stem = String(UnicodeScalar(65 + value % 26)!) + stem
                        value /= 26
                    }
                    if rule.hasPrefix("alphaLc") { stem = stem.lowercased() }
                } else if rule.hasPrefix("roman"), n < 4000 {
                    var value = n
                    stem = ""
                    for (base, symbol) in [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),(50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")] {
                        while value >= base { stem += symbol; value -= base }
                    }
                    if rule.hasPrefix("romanLc") { stem = stem.lowercased() }
                } else if rule.hasPrefix("ea1Chs") || rule.hasPrefix("ea1Cht") {
                    let formatter = NumberFormatter()
                    formatter.locale = Locale(identifier: rule.hasPrefix("ea1Cht") ? "zh_TW" : "zh_CN")
                    formatter.numberStyle = .spellOut
                    stem = formatter.string(from: NSNumber(value: n)) ?? stem
                }
                if rule.hasSuffix("ParenBoth") { return "(\(stem))" }
                if rule.hasSuffix("ParenR") { return stem + ")" }
                return rule.hasSuffix("Plain") ? stem : stem + "."
            }
        }
    }

    var alignment: Alignment = .left
    var lineMultiple: Double?
    var lineHeight: Double?
    var before = 0.0
    var after = 0.0
    var left = 0.0
    var firstLine = 0.0
    var breakWords: Bool?
    var tabInterval: Double?
    var bullet: Bullet?
    var level: Int?
    var right: Double?
    var eastAsianBreak: Bool?

    func hasList(numbered: Bool) -> Bool {
        switch bullet {
        case .numbered: return numbered
        case .symbol: return !numbered
        case nil: return false
        }
    }

    @discardableResult
    static func renumberList(around index: Int, in formats: inout [Self]) -> Int {
        guard formats.indices.contains(index), case let .numbered(_, rule) = formats[index].bullet else { return index + 1 }
        let indent = formats[index].left
        func matches(_ candidate: Int) -> Bool {
            guard formats.indices.contains(candidate), formats[candidate].left == indent,
                  case let .numbered(_, candidateRule) = formats[candidate].bullet else { return false }
            return candidateRule == rule
        }
        var first = index
        while matches(first - 1) { first -= 1 }
        guard case let .numbered(start, _) = formats[first].bullet else { return index + 1 }
        var current = first
        while matches(current) {
            formats[current].bullet = .numbered(min(32_767, max(1, min(start, 32_767)) + current - first), rule)
            current += 1
        }
        return current
    }
}

struct ImportDiagnostic: Codable, Equatable {
    enum Kind: String, Codable {
        case canvas, background, placeholder, font, text, paragraph, geometry, image, crop, unsupported, timing

        var title: String {
            switch self {
            case .canvas: "页面比例调整"
            case .background: "背景近似"
            case .placeholder: "占位框位置近似"
            case .font: "字体替换"
            case .text: "混合文字样式简化"
            case .paragraph: "段落格式近似"
            case .geometry: "对象样式近似"
            case .image: "图片未导入"
            case .crop: "图片裁剪近似"
            case .unsupported: "对象未转换"
            case .timing: "动画或转场未转换"
            }
        }
    }

    enum Impact: String, Codable, CaseIterable, Identifiable {
        case pageUnavailable, contentMissing, appearance

        var id: Self { self }

        var title: String {
            switch self {
            case .pageUnavailable: "页面未读出"
            case .contentMissing: "内容未转换"
            case .appearance: "样式或效果差异"
            }
        }
    }

    let kind: Kind
    let detail: String
    let objectID: UUID?
    var recordedImpact: Impact? = nil

    var impact: Impact {
        if let recordedImpact { return recordedImpact }
        switch kind {
        case .unsupported where detail.hasPrefix("无法转换源"):
            return .pageUnavailable
        case .unsupported, .image:
            // Previous releases attached the object ID when its content did import.
            return objectID == nil ? .contentMissing : .appearance
        default:
            return .appearance
        }
    }

    var title: String {
        switch (impact, kind) {
        case (.pageUnavailable, _): return "整页读取失败"
        case (.appearance, .unsupported): return "部分格式已简化"
        case (.appearance, .image): return "图片效果近似"
        default: return kind.title
        }
    }
}

struct SlideImportReport: Codable, Equatable {
    struct Repair: Codable, Equatable {
        let pdfName: String
        let pdfPage: Int
    }

    let sourceName: String
    let sourcePage: Int
    let diagnostics: [ImportDiagnostic]
    var repair: Repair? = nil
}

struct SlideMovie: Codable, Equatable {
    enum Format: String, Codable { case mp4, mov, m4v, mp3, m4a, wav
        var audio: Bool { [.mp3, .m4a, .wav].contains(self) }
    }
    static let maxBytes = 1024 * 1024 * 1024
    static func accepts(_ count: Int) -> Bool { (1...maxBytes).contains(count) }
    let format: Format
    let bytes: Data
}

struct SlideObject: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case text, image, rectangle, table, connector }

    enum DecorationSource: String, Codable {
        case master, layout
        var title: String { self == .master ? "PPTX 母版" : "PPTX 版式" }
    }

    var id = UUID()
    var kind: Kind = .text
    var x: Double = 72
    var y: Double = 84
    var width: Double = 720
    var height: Double = 90
    var text = "输入文字"
    var fontSize: Double = 36
    var bold = false
    var color = Palette.ink
    var imageID: UUID?
    var movie: SlideMovie?
    var textLayout: SlideTextLayout?
    var textRuns: [SlideTextRun]?
    var characterStyle: SlideCharacterStyle?
    var pictureCrop: PictureCrop?
    var pictureAppearance: PictureAppearance?
    var table: SlideTable?
    var connector: SlideConnector?
    var decorationSource: DecorationSource?
    var locked: Bool?
    var groupID: UUID?
    var objectName: String?
    var teacherOnly: Bool?
    var isCourseFooter: Bool?
    var sourceShapeID: String?
    var sourceGroups: [String]?
    var presetShape: String?
    var outline: ImportedBorder?
    var hollow: Bool?
    var sourcePreview: Bool?
    var teachingRole: String?
    var nestedGroups: [UUID]?
    var typeOptions: AcademicType?
    var playbackOptions: ClipOptions?
    var graphicData: CourseGraphic?
    var vectorPDF: Data?
    var buildEffect: LectureEffect?
    var hasShapeText: Bool?
    var shapeTextColor: String?
    var cornerRadius: Double?

    var isLocked: Bool { locked == true }

    var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    var supportsInlineText: Bool { (kind == .text || kind == .rectangle) && !isLocked }

    var hasRenderedText: Bool {
        kind == .text || (kind == .rectangle && hasShapeText == true && !text.isEmpty)
    }

    var resolvedTextColor: String {
        if kind == .rectangle {
            if let shapeTextColor, shapeTextColor.utf8.count == 6, Int(shapeTextColor, radix: 16) != nil {
                return shapeTextColor
            }
            return hollow == true ? color : (Palette.isDarkFill(color) ? "FFFFFF" : Palette.ink)
        }
        return color
    }

    var asTextRenderObject: SlideObject {
        guard kind == .rectangle else { return self }
        var copy = self
        copy.kind = .text
        if hasShapeText != true {
            copy.text = ""
            copy.textRuns = nil
        }
        copy.color = resolvedTextColor
        if copy.textLayout == nil {
            copy.textLayout = SlideTextLayout(
                insets: .init(left: 10, top: 8, right: 10, bottom: 8),
                paragraphs: [SlideParagraph(alignment: .center)],
                anchor: "ctr",
                autoFit: .shrink
            )
        }
        return copy
    }

    mutating func syncFromTextRenderObject(_ edited: SlideObject) {
        if kind == .rectangle {
            text = edited.text
            fontSize = edited.fontSize
            bold = edited.bold
            shapeTextColor = edited.color
            textLayout = edited.textLayout
            textRuns = edited.textRuns
            characterStyle = edited.characterStyle
            typeOptions = edited.typeOptions
            hasShapeText = edited.text.isEmpty ? nil : true
        } else {
            self = edited
        }
    }

    mutating func prepareShapeForTextEditing() {
        guard kind == .rectangle, hasShapeText != true else { return }
        text = ""
        fontSize = 24
        textRuns = nil
        characterStyle = nil
        shapeTextColor = resolvedTextColor
        if textLayout == nil {
            textLayout = SlideTextLayout(
                insets: .init(left: 10, top: 8, right: 10, bottom: 8),
                paragraphs: [SlideParagraph(alignment: .center)],
                anchor: "ctr",
                autoFit: .shrink
            )
        }
        hasShapeText = true
    }

    mutating func replaceText(with value: String, typingStyle: SlideTextRun? = nil) {
        remapTextRuns(to: value, insertedStyle: typingStyle)
        defer { text = value }
        guard var layout = textLayout, !layout.paragraphs.isEmpty else { return }
        let old = text.components(separatedBy: "\n")
        let new = value.components(separatedBy: "\n")
        guard old.count != new.count else { return }

        let prefix = zip(old, new).prefix(while: { pair in pair.0 == pair.1 }).count
        let suffixLimit = min(old.count, new.count) - prefix
        let suffix = zip(old.reversed(), new.reversed()).prefix(suffixLimit).prefix(while: { pair in pair.0 == pair.1 }).count
        func style(at index: Int) -> SlideParagraph {
            layout.paragraphs.indices.contains(index) ? layout.paragraphs[index] : .init()
        }

        let inherited = style(at: prefix - 1)
        let insertedAfterList = new.count > old.count && old.count == prefix + suffix && inherited.bullet != nil
        let middle = insertedAfterList ? inherited : style(at: min(prefix, old.count - 1))
        var formats = new.indices.map { index in
            if index < prefix { return style(at: index) }
            if index >= new.count - suffix { return style(at: old.count - (new.count - index)) }
            let corresponding = prefix + min(index - prefix, max(0, old.count - prefix - suffix - 1))
            return corresponding < old.count && !insertedAfterList ? style(at: corresponding) : middle
        }
        let renumberStart = max(0, prefix - 1)
        let renumberEnd = min(formats.count, new.count - suffix + 1)
        var next = renumberStart
        while next < renumberEnd { next = SlideParagraph.renumberList(around: next, in: &formats) }
        layout.paragraphs = formats
        textLayout = layout
    }

    var label: String {
        if let objectName, !objectName.isEmpty { return objectName }
        switch kind {
        case .text: return text.split(separator: "\n").first.map { String($0.prefix(26)) } ?? "文本框"
        case .image: return movie == nil ? "图片" : (movie?.format.audio == true ? "音频" : "视频")
        case .rectangle:
            let baseTitle = SlideShapeCatalog.title(for: presetShape)
            if hasShapeText == true, let first = text.split(separator: "\n").first, !first.isEmpty {
                return "\(baseTitle)：" + String(first.prefix(22))
            }
            return baseTitle
        case .table: return "表格"
        case .connector: return "连接线"
        }
    }
}

struct SlideCitation: Codable, Equatable {
    var quotation = ""
    var commentary = ""
    var source = ""
    var location = ""

    var reference: String {
        [source, location].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "，")
    }

    var handoutText: String {
        [("原文", quotation), ("注释", commentary), ("出处", reference)]
            .filter { !$0.1.isEmpty }.map { $0.0 + "　" + $0.1 }.joined(separator: "\n")
    }
}

struct Slide: Codable, Identifiable, Equatable {
    enum TeachingCue: String, Codable, CaseIterable, Identifiable {
        case essential = "必讲", optional = "可略", question = "提问", transition = "转场"
        var id: Self { self }
    }

    var id = UUID()
    var section = ""
    var background = Palette.paper
    var speakerNotes = ""
    var teachingCue: TeachingCue?
    var bookmarked: Bool?
    var citation: SlideCitation?
    var plannedChapterMinutes: Int?
    var objects: [SlideObject] = []
    var importReport: SlideImportReport?
    var hiddenInShow: Bool?
    var teacherOnly: Bool?
    var originalPDFPage: RestorablePDFPage?
    var courseFooterHidden: Bool?
    var gradient: SlideGradient?
    var masterKey: UUID?
    var cut: LectureCut?
    var sourcePart: String?
    var notesPart: String?

    var isBackup: Bool { hiddenInShow == true }

    var title: String {
        let title = objects.lazy.filter { $0.hasRenderedText && $0.decorationSource == nil && $0.isCourseFooter != true && $0.sourcePreview != true }
            .map { $0.text.split(separator: "\n").first.map { String($0.prefix(26)) } ?? "文本框" }.first
        return title ?? "空白页"
    }

    static func titleSlide(_ title: String, subtitle: String) -> Slide {
        Slide(objects: [
            SlideObject(x: 72, y: 113, width: 812, height: 100, text: title, fontSize: 56, bold: true),
            SlideObject(x: 72, y: 224, width: 812, height: 140, text: subtitle, fontSize: 30),
            SlideObject(kind: .rectangle, x: 72, y: 84, width: 64, height: 6, color: Palette.indigo)
        ])
    }

    static func readingSlide() -> Slide {
        var slide = titleSlide("原文与解读", subtitle: "把课堂投影的原文和要点放在这里。")
        slide.speakerNotes = "在这里添加逐字讲稿、史料出处和课堂提问。"
        return slide
    }
}

struct Deck: Codable, Equatable {
    static let size = SlideCanvas.widescreen.size
    var schemaVersion = 1
    var slides: [Slide] = [Slide.titleSlide("新建课件", subtitle: "双击文字开始编辑")]
    var images: [UUID: Data] = [:]
    var importedTitle: String?
    var canvas: SlideCanvas?
    var courseFooter: CourseFooter?
    var classroomShows: [ClassroomShow]?
    var classroomReview: ClassroomReview?
    var academicMasters: [AcademicMaster]?

    func editorPage(after index: Int, direction: Int, matching: Set<UUID>? = nil) -> UUID? {
        guard slides.indices.contains(index), direction == 1 || direction == -1 else { return nil }
        var next = index + direction
        while slides.indices.contains(next) {
            let id = slides[next].id
            if matching?.contains(id) != false { return id }
            next += direction
        }
        return nil
    }

    func firstPresentationIndex(at startingIndex: Int) -> Int? {
        guard !slides.isEmpty else { return nil }
        let start = min(max(0, startingIndex), slides.count - 1)
        if !slides[start].isBackup { return start }
        return presentationIndex(after: start, step: 1) ?? presentationIndex(after: start, step: -1)
    }

    func presentationIndex(after index: Int, step: Int) -> Int? {
        guard step == 1 || step == -1 else { return nil }
        var next = index + step
        while slides.indices.contains(next) {
            if !slides[next].isBackup { return next }
            next += step
        }
        return nil
    }

    func pagesForPDF(includeBackups: Bool) throws -> [(offset: Int, element: Slide)] {
        let pages = slides.enumerated().filter { includeBackups || !$0.element.isBackup }
        guard !pages.isEmpty else { throw SlideExportError.noRegularPages }
        return pages
    }

    func validated() throws -> Deck {
        guard academicMasters?.allSatisfy({ $0.valid }) != false, schemaVersion == 1, canvas?.isValid != false else { throw CocoaError(.fileReadUnknown) }
        var result = self
        if result.slides.isEmpty { result.slides = [Slide()] }
        guard Set(result.slides.map(\.id)).count == result.slides.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var usedImages: Set<UUID> = []
        for slide in result.slides {
            guard slide.gradient?.valid != false, Set(slide.objects.map(\.id)).count == slide.objects.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for object in slide.objects + (slide.originalPDFPage?.objects ?? []) {
                if let movie = object.movie {
                    guard object.kind == .image, SlideMovie.accepts(movie.bytes.count) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
                let validShapeText = object.shapeTextColor.map { $0.utf8.count == 6 && Int($0, radix: 16) != nil } ?? true
                let validCornerRadius = object.cornerRadius.map { $0.isFinite && (0...0.5).contains($0) } ?? true
                guard validShapeText, validCornerRadius, object.buildEffect?.valid != false, object.playbackOptions?.valid != false, object.typeOptions?.valid != false, abs(object.x) <= 10_000, abs(object.y) <= 10_000,
                      (1...10_000).contains(object.width), (1...10_000).contains(object.height),
                      (8...200).contains(object.fontSize), object.textLayout?.isValid != false,
                      object.characterStyle?.isValid != false, object.pictureCrop?.isValid != false,
                      object.outline?.valid != false, object.pictureAppearance?.isValid != false, object.validTextRuns else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                guard object.kind != .table || object.table?.isValid == true,
                      object.kind != .connector || object.connector?.isValid == true else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if object.kind == .image {
                    guard let id = object.imageID, result.images[id] != nil else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    usedImages.insert(id)
                }
            }
        }
        result.images = result.images.filter { usedImages.contains($0.key) }
        return result
    }
}

enum SlideExportError: LocalizedError {
    case noRegularPages
    case noAnnotatedPages

    var errorDescription: String? {
        switch self {
        case .noRegularPages:
            return "课件中只有备用页。请勾选「包含备用页」，或将至少一页设为正片。"
        case .noAnnotatedPages:
            return "本次放映没有可导出的板书标注页。"
        }
    }
}
