import AppKit
import SwiftUI

struct EditorPanelCloseButton: View {
    let title: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

struct EditorFormattingToolbar: View {
    let object: SlideObject?
    let ranges: [Range<Int>]
    var typingStyle: SlideTextRun? = nil
    let insertTextBox: () -> Void
    let update: ((inout SlideObject) -> Void) -> Void
    var formatCharacters: (((inout SlideTextRun) -> Void) -> Void)? = nil
    var stepSize: ((Bool) -> Void)? = nil
    var clearStyle: (() -> Void)? = nil
    let editingText: Bool
    let paintReady: Bool
    var paintLocked: Bool = false
    let paint: () -> Void
    var insertShape: ((String, Int) -> Void)? = nil
    var insertConnector: ((SlideConnector.Arrow, SlideConnector.Arrow) -> Void)? = nil
    var insertRoutedConnector: ((SlideConnector.Arrow, SlideConnector.Arrow, SlideConnector.Routing) -> Void)? = nil
    var openCodeComposer: (() -> Void)? = nil
    var insertAcademicSymbol: ((String, Double) -> Void)? = nil
    @AppStorage("formatToolbarOrder") private var storedOrder = ""
    @AppStorage("formatToolbarOverflow") private var storedOverflow = ""
    @State private var fontFamilies: [String] = []
    @State private var customSize = false
    @State private var paragraphTarget: ParagraphTarget?
    @State private var sizeInput = ""
    @State private var showShapePicker = false
    @State private var showSymbolPopover = false

    private let sizes: [Double] = [8, 9, 10, 11, 12, 13.5, 14, 16, 18, 20, 24, 28, 32, 36, 40, 44, 48, 54, 60, 66, 72, 80, 88, 96]
    private var textRanges: [Range<Int>] { ranges.filter { !$0.isEmpty } }
    private var caretOffset: Int? {
        guard editingText, textRanges.isEmpty else { return nil }
        return ranges.first?.lowerBound
    }
    private var styles: [SlideTextRun] {
        guard let object else { return [] }
        if !textRanges.isEmpty { return object.formattingStyles(in: textRanges) }
        if let typingStyle { return [typingStyle] }
        if let caretOffset { return [object.caretTextStyle(at: caretOffset)] }
        return object.formattingStyles(in: [])
    }
    private var primary: SlideTextRun? { styles.first }
    private var size: Double { primary?.size ?? object?.fontSize ?? 36 }
    private var font: String? { primary?.usesSystemFont == true ? nil : primary?.fontName ?? object?.textLayout?.fontName }
    private var paragraphs: [SlideParagraph] {
        guard let object else { return [] }
        let values = object.paragraphStyles
        return object.paragraphIndices(in: ranges).map { values[$0] }
    }

    private var order: [FormattingGroup] { FormattingGroup.decode(storedOrder, fill: true) }
    private var overflow: Set<FormattingGroup> { Set(FormattingGroup.decode(storedOverflow, fill: false)) }

    private let pinned: Set<FormattingGroup> = [.insert, .bullets, .numbers, .font, .size, .colors, .alignment]
    private var mixedSize: Bool {
        guard let object else { return false }
        return Set(styles.map { $0.size ?? object.fontSize }).count > 1
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            formatRow(extra: 3)
            formatRow(extra: 2)
            formatRow(extra: 1)
            formatRow(extra: 0)
            formatRow(extra: 0, minimal: true)
        }
        .frame(height: 36)
        .padding(.horizontal, 14)
        .background(Color(nsColor: .controlBackgroundColor))
        .onAppear {
            if fontFamilies.isEmpty {
                fontFamilies = NSFontManager.shared.availableFontFamilies.sorted {
                    $0.localizedStandardCompare($1) == .orderedAscending
                }
            }
        }
        .sheet(item: $paragraphTarget) { target in
            ParagraphPanel(target: target) { draft in
                update { item in
                    guard item.id == target.id else { return }
                    item.formatParagraphs(in: target.ranges) { _, paragraph in
                        draft.apply(to: &paragraph)
                    }
                }
            }
        }
        .alert("输入字号", isPresented: $customSize) {
            TextField("8–200", text: $sizeInput)
            Button("取消", role: .cancel) {}
            Button("应用") {
                if let value = Double(sizeInput.trimmingCharacters(in: .whitespaces)), (8...200).contains(value) {
                    format { $0.size = value }
                }
            }
        } message: { Text("可输入 8 到 200 磅，支持小数。") }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("常用工具")
    }

    private func formatRow(extra: Int, minimal: Bool = false) -> some View {
        let fixed = order.filter { pinned.contains($0) && (!minimal || [.insert, .font, .size].contains($0)) }
        let visible = fixed + Array(order.filter { !pinned.contains($0) && !overflow.contains($0) }.prefix(extra))
        let deferred = order.filter { !visible.contains($0) }
        return HStack(spacing: 0) {
            ForEach(visible) { item in
                if item != visible.first { Spacer(minLength: 4) }
                group(item).fixedSize()
            }
            Spacer(minLength: 5)
            Button {
                guard let object, let first = paragraphs.first else { return }
                paragraphTarget = ParagraphTarget(id: object.id, ranges: ranges, first: first, count: paragraphs.count)
            } label: {
                Label("段落", systemImage: "paragraph").labelStyle(.titleAndIcon)
            }
            .fixedSize()
            .disabled(object == nil)
            .help("编辑段落的对齐、缩进、间距与换行")
            .accessibilityIdentifier("edit-paragraph")
            if paintReady || object != nil { Spacer(minLength: 6) }
            if paintReady {
                Label(paintLocked ? "连续格式刷" : "点击或选字应用", systemImage: "paintbrush.fill")
                    .foregroundStyle(Color.accentColor)
                    .help("点击目标文本框或拖选文字即可自动应用格式（按 Esc 或再次点击退出）。")
                    .lineLimit(1)
                Button("退出", action: paint)
            } else if let object {
                let scope = !textRanges.isEmpty ? "所选文字" : editingText ? (typingStyle != nil ? "新输入文字" : "光标处") : "整个文本框"
                Text(scope).font(.caption).foregroundStyle(.secondary)
                    .help(editingText && textRanges.isEmpty ? "字体格式将用于新输入文字；列表与对齐作用于当前段落。" : object.label)
                    .fixedSize().accessibilityIdentifier("formatting-scope")
            }
            if !deferred.isEmpty {
                Spacer(minLength: 6)
                Button("更多") { showOverflow.toggle() }
                    .fixedSize()
                    .popover(isPresented: $showOverflow) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(deferred) { item in HStack { group(item) } }
                        }.padding(12)
                    }
            }
        }
    }

    @State private var showOverflow = false

    @ViewBuilder
    private func group(_ item: FormattingGroup, compact: Bool = false) -> some View {
        if item == .insert {
            HStack(spacing: 4) {
                Button(action: insertTextBox) { Label("文本框", systemImage: "textbox") }
                    .buttonStyle(.bordered)
                    .help("添加文本框（⌘⇧T）")
                    .accessibilityIdentifier("insert-text-box")
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                if let insertShape {
                    Button { showShapePicker.toggle() } label: { Label("形状", systemImage: "square.on.circle") }
                        .buttonStyle(.bordered)
                        .help("插入形状、箭头与连接线")
                        .accessibilityIdentifier("insert-shape")
                        .popover(isPresented: $showShapePicker, arrowEdge: .bottom) {
                            ShapePickerPopover(insertShape: { preset, style in
                                showShapePicker = false
                                insertShape(preset, style)
                            }, insertConnector: { start, end in
                                showShapePicker = false
                                insertConnector?(start, end)
                            }, insertRoutedConnector: insertRoutedConnector.map { callback in
                                { start, end, routing in
                                    showShapePicker = false
                                    callback(start, end, routing)
                                }
                            })
                        }
                }
                if let openCodeComposer {
                    Button(action: openCodeComposer) {
                        Label("代码", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    .buttonStyle(.bordered)
                    .help("插入语法高亮代码块")
                    .accessibilityIdentifier("insert-code-block")
                }
                if let insertAcademicSymbol {
                    Button { showSymbolPopover.toggle() } label: {
                        Label("符号", systemImage: "function")
                    }
                    .buttonStyle(.bordered)
                    .help("插入希腊字母、数学符号与上下标")
                    .accessibilityIdentifier("insert-academic-symbol")
                    .popover(isPresented: $showSymbolPopover, arrowEdge: .bottom) {
                        AcademicSymbolPopover(
                            insertSymbol: { symbol, baseline in
                                insertAcademicSymbol(symbol, baseline)
                            },
                            toggleSuperscript: {
                                let value = isActive { $0.baseline > 0 } ? 0 : 0.3
                                format { $0.baseline = value }
                            },
                            toggleSubscript: {
                                let value = isActive { $0.baseline < 0 } ? 0 : -0.25
                                format { $0.baseline = value }
                            },
                            canToggleBaseline: object != nil
                        )
                    }
                }
            }
        } else {
            HStack(spacing: 4) {
                switch item {
                case .insert: EmptyView()
                case .bullets:
                    tool("项目符号（⌘⇧8）", icon: "list.bullet", active: selectedBullets(numbered: false)) { bullets(numbered: false) }
                case .numbers:
                    tool("编号（⌘⇧7）", icon: "list.number", active: selectedBullets(numbered: true)) { bullets(numbered: true) }
                case .font:
                    fontMenu(compact: compact)
                case .size:
                    sizeMenu
                    if !compact {
                    tool("增大字号（⌘⇧.）", icon: "textformat.size.larger") { changeSize(by: true) }
                    tool("减小字号（⌘⇧,）", icon: "textformat.size.smaller") { changeSize(by: false) }
                    tool("清除文字格式（⌘\\）", icon: "eraser") { clearFormatting() }
                    }
                case .emphasis:
                    tool("粗体（⌘B）", icon: "bold", active: isActive { $0.bold }) {
                        let value = !isActive { $0.bold }
                        format { $0.bold = value }
                    }
                    tool("斜体（⌘I）", icon: "italic", active: characterActive(\.italic)) { toggle(\.italic) }
                    tool("下划线（⌘U）", icon: "underline", active: characterActive(\.underline)) { toggle(\.underline) }
                    tool("删除线（⌘⇧X）", icon: "strikethrough", active: characterActive(\.strikethrough)) { toggle(\.strikethrough) }
                    tool("上标（⌃⌘=）", icon: "textformat.superscript", active: isActive { $0.baseline > 0 }) {
                        let value = isActive { $0.baseline > 0 } ? 0 : 0.3
                        format { $0.baseline = value }
                    }
                    tool("下标（⌃⌘-）", icon: "textformat.subscript", active: isActive { $0.baseline < 0 }) {
                        let value = isActive { $0.baseline < 0 } ? 0 : -0.25
                        format { $0.baseline = value }
                    }
                    compactMenu("字间距", icon: "arrow.left.and.right") {
                        spacing("紧密", -1.5)
                        spacing("标准", 0)
                        spacing("加宽", 1.5)
                        spacing("更宽", 3)
                    }
                    compactMenu("更改大小写", icon: "textformat") {
                        Button("全部大写") { update { $0.changeLetterCase(in: textRanges, uppercase: true) } }
                        Button("全部小写") { update { $0.changeLetterCase(in: textRanges, uppercase: false) } }
                    }
                case .highlight:
                    compactMenu("文字高亮", icon: "highlighter", color: primary?.characterStyle?.highlight ?? "FFE766") {
                        Button("取消高亮") { changeCharacter { $0.highlight = nil } }
                        colorChoices([("黄色", "FFE766"), ("绿色", "B7EB90"), ("浅蓝", "A9DBFA"),
                                      ("粉色", "F8B9D9"), ("橙色", "FFD092")]) { value in
                            changeCharacter { $0.highlight = value }
                        }
                    }
                case .colors:
                    compactMenu("文字颜色", icon: "character", color: primary?.color ?? Palette.ink) {
                        colorChoices([("墨黑", Palette.ink), ("红色", "D62637"), ("蓝色", "2257BC"),
                                      ("绿色", "287840"), ("紫色", Palette.indigo), ("白色", "FFFFFF")]) { value in
                            format { $0.color = value }
                        }
                    }
                case .alignment:
                    if compact {
                        Menu {
                            ForEach(SlideParagraph.Alignment.allCases, id: \.self) { value in
                                Button(alignmentName(value)) {
                                    update { $0.formatParagraphs(in: ranges) { _, paragraph in paragraph.alignment = value } }
                                }
                            }
                            Divider()
                            verticalAndAutoFitItems
                            Divider()
                            Button("减少缩进") { indent(by: -16) }
                            Button("增加缩进") { indent(by: 16) }
                            lineSpacing("单倍行距", 1)
                            lineSpacing("1.5 倍行距", 1.5)
                            lineSpacing("双倍行距", 2)
                            Button("清除文字格式", action: clearFormatting)
                        } label: { Label("对齐", systemImage: "text.alignleft") }
                    } else {
                    tool("减少缩进（⇧Tab / ⌥⌘[）", icon: "decrease.indent") { indent(by: -16) }
                    tool("增加缩进（Tab / ⌥⌘]）", icon: "increase.indent") { indent(by: 16) }
                    alignment("左对齐（⌘⇧L）", "text.alignleft", .left)
                    alignment("居中（⌘⇧E）", "text.aligncenter", .center)
                    alignment("右对齐（⌘⇧R）", "text.alignright", .right)
                    alignment("两端对齐（⌘⇧J）", "text.justify", .justified)
                    alignment("分散对齐", "text.justify.left", .distributed)
                    compactMenu("行距", icon: "line.3.horizontal.decrease") {
                        lineSpacing("单倍行距", 1)
                        lineSpacing("1.25 倍行距", 1.25)
                        lineSpacing("1.5 倍行距", 1.5)
                        lineSpacing("双倍行距", 2)
                    }
                    compactMenu("垂直对齐与自动调整", icon: "arrow.up.and.down.text.horizontal") {
                        verticalAndAutoFitItems
                    }
                    }
                case .paint:
                    tool(paintReady ? "退出格式刷" : "复制文字格式（⌥⌘C，按住 ⌥ 点击可连续刷多处）", icon: "paintbrush", active: paintReady, action: paint)
                }
            }.disabled(object == nil)
        }
    }

    private var rule: some View { Divider().frame(height: 20).padding(.horizontal, 3) }

    private func alignmentName(_ alignment: SlideParagraph.Alignment) -> String {
        switch alignment {
        case .left: "左对齐"
        case .center: "居中"
        case .right: "右对齐"
        case .justified: "两端对齐"
        case .distributed: "分散对齐"
        }
    }

    private func fontMenu(compact: Bool) -> some View {
        Menu {
            Button("系统字体") { setFont(nil) }
            let preferred = ["Songti SC", "PingFang SC", "Heiti SC", "Kaiti SC", "Arial", "Times New Roman"]
                .filter { fontFamilies.contains($0) }
            ForEach(preferred, id: \.self) { value in Button(value) { setFont(value) } }
            Divider()
            Menu("所有本机字体") {
                ForEach(fontFamilies, id: \.self) { value in Button(value) { setFont(value) } }
            }
        } label: {
            Text(font ?? "系统字体").lineLimit(1).frame(width: compact ? 90 : 112, alignment: .leading)
        }
        .fixedSize()
        .accessibilityLabel("字体")
        .help("字体")
    }

    private var sizeMenu: some View {
        Menu {
            ForEach(sizes, id: \.self) { value in
                Button(value.formatted()) { format { $0.size = value } }
            }
            Button("自定义字号…") { sizeInput = String(size); customSize = true }
        } label: {
            Text(object == nil ? "—" : mixedSize ? "混合" : size.formatted(.number.precision(.fractionLength(0...2))))
                .monospacedDigit().frame(minWidth: 30)
        }
        .fixedSize()
        .accessibilityLabel("字号")
        .help("字号")
    }

    private func tool(_ title: String, icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 26, height: 25)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .background(active ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func compactMenu<Content: View>(_ title: String, icon: String, color: String? = nil,
                                             @ViewBuilder content: () -> Content) -> some View {
        let entries = content()
        return Menu { entries } label: {
            VStack(spacing: 1) {
                Image(systemName: icon)
                if let color { Rectangle().fill(Color(nsColor: Palette.color(color))).frame(width: 14, height: 2) }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(title)
        .accessibilityLabel(title)
    }

    private func colorChoices(_ choices: [(String, String)], apply: @escaping (String) -> Void) -> some View {
        ForEach(choices.indices, id: \.self) { index in
            let (name, value) = choices[index]
            Button(name) { apply(value) }
        }
    }

    private func isActive(_ predicate: (SlideTextRun) -> Bool) -> Bool {
        !styles.isEmpty && styles.allSatisfy(predicate)
    }

    private func characterActive(_ key: KeyPath<SlideCharacterStyle, Bool>) -> Bool {
        isActive { $0.characterStyle?[keyPath: key] == true }
    }

    private func toggle(_ key: WritableKeyPath<SlideCharacterStyle, Bool>) {
        let value = !characterActive(key)
        changeCharacter { $0[keyPath: key] = value }
    }

    private func format(_ transform: @escaping (inout SlideTextRun) -> Void) {
        if let formatCharacters {
            formatCharacters(transform)
        } else {
            update { $0.formatCharacters(in: textRanges, transform) }
        }
    }

    private func changeCharacter(_ transform: @escaping (inout SlideCharacterStyle) -> Void) {
        format { run in
            var value = run.characterStyle ?? .init()
            transform(&value)
            run.characterStyle = value == .init() ? nil : value
        }
    }

    private func setFont(_ family: String?) {
        let useSystem = family == nil && (!textRanges.isEmpty || editingText) && object?.textLayout?.fontName != nil
        format {
            $0.fontName = family
            $0.usesSystemFont = useSystem ? true : nil
        }
    }

    private func clearFormatting() {
        if let clearStyle {
            clearStyle()
        } else {
            update { $0.clearCharacterFormatting(in: textRanges) }
        }
    }

    private func changeSize(by increase: Bool) {
        if let stepSize {
            stepSize(increase)
        } else {
            update { $0.stepFontSize(in: textRanges, increase: increase) }
        }
    }

    private func spacing(_ title: String, _ value: Double) -> some View {
        Button(title) { changeCharacter { $0.spacing = value } }
    }

    private func selectedBullets(numbered: Bool) -> Bool {
        !paragraphs.isEmpty && paragraphs.allSatisfy { $0.hasList(numbered: numbered) }
    }

    private func bullets(numbered: Bool) {
        update { $0.toggleList(in: ranges, numbered: numbered) }
    }

    private func indent(by value: Double) {
        update { $0.indentParagraphs(in: ranges, increase: value > 0) }
    }

    private func alignment(_ label: String, _ icon: String, _ value: SlideParagraph.Alignment) -> some View {
        tool(label, icon: icon, active: !paragraphs.isEmpty && paragraphs.allSatisfy { $0.alignment == value }) {
            update { $0.formatParagraphs(in: ranges) { _, paragraph in paragraph.alignment = value } }
        }
    }

    private func lineSpacing(_ title: String, _ multiple: Double) -> some View {
        Button(title) {
            update { $0.formatParagraphs(in: ranges) { _, paragraph in
                paragraph.lineMultiple = multiple
                paragraph.lineHeight = nil
            } }
        }
    }

    @ViewBuilder
    private var verticalAndAutoFitItems: some View {
        let currentAnchor = object?.textLayout?.anchor ?? "t"
        Button(currentAnchor == "t" ? "✓ 顶端对齐" : "顶端对齐") {
            setVerticalAnchor("t")
        }
        Button(currentAnchor == "ctr" ? "✓ 垂直居中" : "垂直居中") {
            setVerticalAnchor("ctr")
        }
        Button(currentAnchor == "b" ? "✓ 底端对齐" : "底端对齐") {
            setVerticalAnchor("b")
        }
        Divider()
        let currentFit = object?.textLayout?.autoFit ?? .grow
        Button(currentFit == .grow ? "✓ 框高随文字自动撑开" : "框高随文字自动撑开") {
            setAutoFit(.grow)
        }
        Button(currentFit == .shrink ? "✓ 溢出时自动缩小字号" : "溢出时自动缩小字号") {
            setAutoFit(.shrink)
        }
        Button(currentFit == .fixed ? "✓ 固定文本框尺寸" : "固定文本框尺寸") {
            setAutoFit(.fixed)
        }
    }

    private func setVerticalAnchor(_ anchor: String) {
        update { item in
            var layout = item.textLayout ?? .init()
            layout.anchor = anchor == "t" ? nil : anchor
            item.textLayout = layout == .init() ? nil : layout
        }
    }

    private func setAutoFit(_ mode: SlideTextLayout.AutoFit) {
        update { item in
            var layout = item.textLayout ?? .init()
            layout.autoFit = mode == .grow ? nil : mode
            item.textLayout = layout == .init() ? nil : layout
        }
    }
}

struct CanvasMiniToolbar: View {
    static let defaultSize = CGSize(width: 396, height: 34)

    static func placement(
        for selectionRect: CGRect,
        objectOrigin: CGPoint,
        canvasSize: CGSize,
        toolbarSize: CGSize = defaultSize
    ) -> CGPoint {
        let global = selectionRect.offsetBy(dx: objectOrigin.x, dy: objectOrigin.y)
        let halfW = toolbarSize.width / 2
        let halfH = toolbarSize.height / 2
        let minX = min(canvasSize.width / 2, 6 + halfW)
        let maxX = max(minX, canvasSize.width - 6 - halfW)
        let clampedX = min(maxX, max(minX, global.midX))

        let aboveY = global.minY - 8 - halfH
        let minY = min(canvasSize.height / 2, 6 + halfH)
        let maxY = max(minY, canvasSize.height - 6 - halfH)
        let chosenY: CGFloat
        if aboveY - halfH >= 6 {
            chosenY = aboveY
        } else {
            chosenY = min(maxY, global.maxY + 8 + halfH)
        }
        return CGPoint(x: clampedX, y: min(maxY, max(minY, chosenY)))
    }

    let object: SlideObject
    let ranges: [Range<Int>]
    let formatCharacters: ((inout SlideTextRun) -> Void) -> Void
    let stepSize: (Bool) -> Void
    let toggleBullet: () -> Void
    let paintReady: Bool
    let paint: () -> Void

    private var nonEmptyRanges: [Range<Int>] { ranges.filter { !$0.isEmpty } }
    private var styles: [SlideTextRun] {
        let list = object.formattingStyles(in: nonEmptyRanges)
        return list.isEmpty ? [object.baseTextStyle] : list
    }
    private var primary: SlideTextRun { styles.first ?? object.baseTextStyle }
    private var size: Double { primary.size ?? object.fontSize }
    private var paragraphs: [SlideParagraph] {
        let all = object.paragraphStyles
        return object.paragraphIndices(in: nonEmptyRanges).compactMap { all.indices.contains($0) ? all[$0] : nil }
    }

    private let quickColors: [(String, String)] = [
        ("墨黑", Palette.ink),
        ("红色", "D62637"),
        ("蓝色", "2257BC"),
        ("绿色", "287840"),
        ("紫色", Palette.indigo),
        ("白色", "FFFFFF")
    ]

    var body: some View {
        HStack(spacing: 3) {
            miniButton("减小字号", icon: "textformat.size.smaller") { stepSize(false) }
            Text(size.formatted(.number.precision(.fractionLength(0...1))))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 22)
            miniButton("增大字号", icon: "textformat.size.larger") { stepSize(true) }

            divider

            miniButton("粗体", icon: "bold", active: styles.allSatisfy(\.bold)) {
                let next = !styles.allSatisfy(\.bold)
                formatCharacters { $0.bold = next }
            }
            miniButton("斜体", icon: "italic", active: styles.allSatisfy { $0.characterStyle?.italic == true }) {
                let next = !styles.allSatisfy { $0.characterStyle?.italic == true }
                changeCharacter { $0.italic = next }
            }
            miniButton("下划线", icon: "underline", active: styles.allSatisfy { $0.characterStyle?.underline == true }) {
                let next = !styles.allSatisfy { $0.characterStyle?.underline == true }
                changeCharacter { $0.underline = next }
            }
            miniButton("删除线", icon: "strikethrough", active: styles.allSatisfy { $0.characterStyle?.strikethrough == true }) {
                let next = !styles.allSatisfy { $0.characterStyle?.strikethrough == true }
                changeCharacter { $0.strikethrough = next }
            }
            miniButton("上标", icon: "textformat.superscript", active: styles.allSatisfy { $0.baseline > 0 }) {
                let next = styles.allSatisfy { $0.baseline > 0 } ? 0.0 : 0.3
                formatCharacters { $0.baseline = next }
            }
            miniButton("下标", icon: "textformat.subscript", active: styles.allSatisfy { $0.baseline < 0 }) {
                let next = styles.allSatisfy { $0.baseline < 0 } ? 0.0 : -0.25
                formatCharacters { $0.baseline = next }
            }

            divider

            HStack(spacing: 4) {
                ForEach(quickColors.indices, id: \.self) { idx in
                    let (name, hex) = quickColors[idx]
                    Button {
                        formatCharacters { $0.color = hex }
                    } label: {
                        Circle()
                            .fill(Color(nsColor: Palette.color(hex)))
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.28), lineWidth: 1))
                            .frame(width: 13, height: 13)
                    }
                    .buttonStyle(.plain)
                    .help("文字颜色：\(name)")
                    .accessibilityLabel("文字颜色：\(name)")
                }
            }
            .padding(.horizontal, 2)

            let highlighted = styles.allSatisfy { $0.characterStyle?.highlight != nil }
            miniButton(highlighted ? "取消高亮" : "黄色高亮", icon: "highlighter", active: highlighted) {
                changeCharacter { $0.highlight = highlighted ? nil : "FFE766" }
            }

            divider

            let bulleted = !paragraphs.isEmpty && paragraphs.allSatisfy { $0.hasList(numbered: false) }
            miniButton("项目符号", icon: "list.bullet", active: bulleted, action: toggleBullet)
            miniButton("格式刷", icon: "paintbrush", active: paintReady, action: paint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .accessibilityIdentifier("canvas-mini-toolbar")
    }

    private var divider: some View {
        Divider().frame(height: 16).padding(.horizontal, 2)
    }

    private func miniButton(_ title: String, icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 22, height: 22)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .background(active ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func changeCharacter(_ transform: @escaping (inout SlideCharacterStyle) -> Void) {
        formatCharacters { run in
            var value = run.characterStyle ?? .init()
            transform(&value)
            run.characterStyle = value == .init() ? nil : value
        }
    }
}


enum FormattingGroup: String, CaseIterable, Identifiable {
    case insert = "文本框", bullets = "项目符号", numbers = "编号", font = "字体", size = "字号"
    case emphasis = "字形与间距", highlight = "高亮", colors = "文字颜色", alignment = "对齐与段落", paint = "格式刷"
    var id: Self { self }

    static func decode(_ encoded: String, fill: Bool) -> [Self] {
        var result: [Self] = []
        for raw in encoded.split(separator: ",") {
            if let item = Self(rawValue: String(raw)), !result.contains(item) { result.append(item) }
        }
        if fill { result += allCases.filter { !result.contains($0) } }
        return result
    }

    static func encode(_ items: [Self]) -> String { items.map(\.rawValue).joined(separator: ",") }
}

struct FormattingToolbarSettings: View {
    @AppStorage("formatToolbarOrder") private var storedOrder = ""
    @AppStorage("formatToolbarOverflow") private var storedOverflow = ""
    @Environment(\.dismiss) private var dismiss
    @State private var order = FormattingGroup.allCases
    @State private var hidden = Set<FormattingGroup>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("自定义编辑工具栏").font(.title2.bold())
            Text("拖动调整同一区域内的顺序。常用工具固定在顶部，其余可收进「更多格式」。").font(.caption)
            List(order) { group in
                HStack {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                    Text(group.rawValue)
                    Spacer()
                    Toggle("收进更多", isOn: Binding(get: { hidden.contains(group) }, set: {
                        if $0 { hidden.insert(group) } else { hidden.remove(group) }
                    })).disabled([FormattingGroup.insert, .bullets, .numbers, .font, .size, .colors, .alignment].contains(group))
                }
                .draggable(group.rawValue)
                .dropDestination(for: String.self) { values, _ in
                    guard let value = values.first, let from = FormattingGroup(rawValue: value),
                          let start = order.firstIndex(of: from), let end = order.firstIndex(of: group),
                          start != end else { return false }
                    order.move(fromOffsets: IndexSet(integer: start), toOffset: end > start ? end + 1 : end)
                    return true
                }
            }
            HStack {
                Button("恢复默认") { order = FormattingGroup.allCases; hidden = [] }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存布局") {
                    storedOrder = FormattingGroup.encode(order)
                    storedOverflow = FormattingGroup.encode(order.filter { hidden.contains($0) })
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 430, height: 360)
         .onAppear {
             order = FormattingGroup.decode(storedOrder, fill: true)
             hidden = Set(FormattingGroup.decode(storedOverflow, fill: false))
         }
    }
}
