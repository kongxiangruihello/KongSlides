import AppKit
import CoreText
import SwiftUI

enum SlideFonts {
    private static let rulesKey = "KongSlides.fontSubstitutions.v1"
    private static let aliases = [
        "宋体": "Songti SC", "simsun": "Songti SC", "新宋体": "Songti SC", "nsimsun": "Songti SC",
        "黑体": "Heiti SC", "simhei": "Heiti SC", "楷体": "Kaiti SC", "kaiti": "Kaiti SC",
        "仿宋": "STFangsong", "fangsong": "STFangsong", "微软雅黑": "PingFang SC",
        "microsoft yahei": "PingFang SC", "微軟正黑體": "PingFang TC", "mingliu": "Songti TC",
        "標楷體": "Kaiti TC", "d f kai-sb": "Kaiti TC", "dfkai-sb": "Kaiti TC"
    ]
    static func suggestion(_ name: String) -> String? {
        let saved = UserDefaults.standard.dictionary(forKey: rulesKey)?[name] as? String
        return saved ?? aliases[name.lowercased()]
    }
    static func remember(_ name: String, replacement: String?) {
        var rules = UserDefaults.standard.dictionary(forKey: rulesKey) as? [String:String] ?? [:]
        rules[name] = replacement
        UserDefaults.standard.set(rules, forKey: rulesKey)
    }
    static func named(_ name: String, size: CGFloat) -> NSFont? {
        if let font = NSFont(name: name, size: size) { return font }
        let family = NSFontManager.shared.availableFontFamilies.contains(name)
        return family ? NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: name]), size: size) : nil
    }

    static func typeface(_ name: String?, size: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
        let fallback = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        let font = name.flatMap { requested in
            named(requested, size: size) ?? suggestion(requested).flatMap { named($0, size: size) }
        } ?? fallback
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if !italic && !bold { return font }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: size)
            ?? (italic ? NSFontManager.shared.convert(fallback, toHaveTrait: .italicFontMask) : fallback)
    }

    static func requested(in deck: Deck) -> [String] {
        let objects = deck.slides.lazy.flatMap(\.objects)
        let names = objects.flatMap { object -> [String] in
            let text = object.table?.cells.map(\.textObject) ?? (object.kind == .text ? [object] : [])
            return text.flatMap { item in
                [item.textLayout?.fontName].compactMap { $0 } + (item.textRuns ?? []).compactMap(\.fontName)
            }
        }
        return Set(names).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func replace(_ old: String, with replacement: String, in deck: inout Deck) {
        guard old != replacement else { return }
        func change(_ layout: inout SlideTextLayout?, _ runs: inout [SlideTextRun]?) {
            if layout?.fontName == old { layout?.fontName = replacement }
            guard var styled = runs else { return }
            for index in styled.indices where styled[index].fontName == old { styled[index].fontName = replacement }
            runs = styled
        }
        for slide in deck.slides.indices {
            for index in deck.slides[slide].objects.indices {
                var object = deck.slides[slide].objects[index]
                if object.kind == .text { change(&object.textLayout, &object.textRuns) }
                if var table = object.table {
                    for cell in table.cells.indices {
                        var updated = table.cells[cell]
                        change(&updated.layout, &updated.runs)
                        table.cells[cell] = updated
                    }
                    object.table = table
                }
                if object != deck.slides[slide].objects[index] { deck.slides[slide].objects[index] = object }
            }
        }
    }
}

struct CJKFontAudit {
    struct Finding {
        var missing: [Character] = []
        var substituted: [Character] = []
        var unavailable = Set<String>()
    }

    private struct Probe: Hashable {
        let glyph: Character
        let requested: String?
    }

    private enum Coverage {
        case available, substituted, missing
    }

    private var checked: [Probe: Coverage] = [:]
    private var fonts: [String: NSFont] = [:]
    private var unavailable = Set<String>()

    mutating func inspect(_ object: SlideObject) -> Finding {
        var result = Finding()
        var seenMissing = Set<Character>()
        var seenSubstitution = Set<Character>()
        for (segment, run) in object.textSegments(in: 0..<object.text.utf16.count) {
            let requested = run?.usesSystemFont == true ? nil : run?.fontName ?? object.textLayout?.fontName
            let font: NSFont
            if let requested {
                if let known = fonts[requested] {
                    font = known
                } else if !unavailable.contains(requested), let found = SlideFonts.named(requested, size: 18) {
                    fonts[requested] = found
                    font = found
                } else {
                    unavailable.insert(requested)
                    result.unavailable.insert(requested)
                    font = SlideFonts.typeface(requested, size: 18)
                }
            } else {
                font = NSFont.systemFont(ofSize: 18)
            }
            for char in segment where char.unicodeScalars.contains(where: Self.isCJK) {
                let probe = Probe(glyph: char, requested: requested)
                let value: Coverage
                if let existing = checked[probe] {
                    value = existing
                } else {
                    value = Self.coverage(char, using: font, explicit: requested != nil)
                    checked[probe] = value
                }
                switch value {
                case .missing:
                    if seenMissing.insert(char).inserted { result.missing.append(char) }
                case .substituted:
                    if seenSubstitution.insert(char).inserted { result.substituted.append(char) }
                case .available: break
                }
            }
        }
        return result
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (0x3400...0x4DBF).contains(value) || (0x4E00...0x9FFF).contains(value) ||
            (0xF900...0xFAFF).contains(value) || (0x20000...0x3347F).contains(value)
    }

    private static func coverage(_ character: Character, using font: NSFont, explicit: Bool) -> Coverage {
        let text = NSAttributedString(string: String(character), attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(text as CFAttributedString)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else { return .missing }
        var substituted = false
        var hasGlyph = false
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            hasGlyph = true
            var glyphs = [CGGlyph](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            if glyphs.contains(0) { return .missing }
            if explicit, let actual = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] {
                let raw = actual as CFTypeRef
                guard CFGetTypeID(raw) == CTFontGetTypeID() else { continue }
                let actualFont = unsafeBitCast(raw, to: CTFont.self)
                if (CTFontCopyFamilyName(actualFont) as String) != font.familyName { substituted = true }
            }
        }
        if !hasGlyph { return .missing }
        return substituted ? .substituted : .available
    }
}

struct FontReplacementView: View {
    let names: [String]
    let apply: (String, String, Bool) -> Void
    @State private var scope = 1
    @Environment(\.dismiss) private var dismiss
    @State private var source = ""
    @State private var replacement = ""
    @State private var families: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("全文替换字体").font(.title2.weight(.semibold))
            if names.isEmpty {
                Text("这份课件未指定字体，正文使用系统字体。").foregroundStyle(.secondary)
            } else {
                Picker("原字体", selection: $source) {
                    ForEach(names, id: \.self) { name in
                        Text(SlideFonts.named(name, size: 12) == nil ? "\(name)（本机缺少）" : name).tag(name)
                    }
                }
                Picker("替换为", selection: $replacement) {
                    Text("选择本机字体").tag("")
                    ForEach(families, id: \.self) { Text($0).tag($0) }
                }
                Picker("应用范围", selection: $scope) {
                    Text("仅当前页").tag(0)
                    Text("整份课件").tag(1)
                    Text("整份并记住缺失字体替代").tag(2)
                }
                if let suggested = SlideFonts.suggestion(source) {
                    HStack {
                        Text("替代字体建议  " + suggested)
                        Button("使用建议") { replacement = suggested }
                            .disabled(SlideFonts.named(suggested, size: 12) == nil)
                        Button("清除记忆") { SlideFonts.remember(source, replacement: nil); replacement = "" }
                    }
                }
                Text("保留字号、颜色与上下标。记住的规则只在本机缺少原字体时自动用于显示。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("替换") {
                    if scope == 2 { SlideFonts.remember(source, replacement: replacement) }
                    apply(source, replacement, scope == 0)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(source.isEmpty || replacement.isEmpty || source == replacement)
            }
        }
        .padding(22).frame(width: 450)
        .onAppear {
            source = names.first { SlideFonts.named($0, size: 12) == nil } ?? names.first ?? ""
            families = NSFontManager.shared.availableFontFamilies.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }
}
