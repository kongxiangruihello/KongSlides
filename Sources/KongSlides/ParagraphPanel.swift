import SwiftUI

struct ParagraphTarget: Identifiable {
    let id: UUID
    let ranges: [Range<Int>]
    let first: SlideParagraph
    let count: Int
}

struct ParagraphDraft {
    enum Spacing: String, CaseIterable {
        case single = "单倍行距", oneHalf = "1.5 倍行距", double = "双倍行距"
        case fixed = "固定值", multiple = "多倍行距"
    }
    enum Indent: String, CaseIterable {
        case none = "（无）", first = "首行缩进", hanging = "悬挂缩进"
    }
    static let cm = 72.0 / 2.54
    var alignment: SlideParagraph.Alignment
    var left: Double
    var indent: Indent
    var depth: Double
    var before: Double
    var after: Double
    var spacing: Spacing
    var height: Double
    var multiple: Double
    var wrap: Bool
    var customTabs: Bool
    var tabs: Double
    var changes = Set<PartialKeyPath<ParagraphDraft>>()

    init(_ p: SlideParagraph) {
        alignment = p.alignment
        left = max(0, p.left + min(0, p.firstLine)) / Self.cm
        indent = p.firstLine < 0 ? .hanging : p.firstLine > 0 ? .first : .none
        depth = p.firstLine == 0 ? 0.74 : abs(p.firstLine) / Self.cm
        before = p.before
        after = p.after
        height = p.lineHeight ?? 24
        multiple = p.lineMultiple ?? 1
        if p.lineHeight != nil { spacing = .fixed }
        else if multiple == 1 { spacing = .single }
        else if multiple == 1.5 { spacing = .oneHalf }
        else if multiple == 2 { spacing = .double }
        else { spacing = .multiple }
        wrap = p.breakWords ?? false
        customTabs = p.tabInterval != nil
        tabs = (p.tabInterval ?? 36) / Self.cm
    }

    func apply(to p: inout SlideParagraph) {
        if changes.contains(\.alignment) { p.alignment = alignment }
        if changes.contains(\.before) { p.before = before }
        if changes.contains(\.after) { p.after = after }
        if changes.contains(\.wrap) { p.breakWords = wrap }
        if changes.contains(\.customTabs) || changes.contains(\.tabs) {
            p.tabInterval = customTabs ? tabs * Self.cm : nil
        }
        if changes.contains(\.left) || changes.contains(\.indent) || changes.contains(\.depth) {
            let origin = changes.contains(\.left) ? left * Self.cm : max(0, p.left + min(0, p.firstLine))
            if changes.contains(\.indent) || changes.contains(\.depth) {
                p.firstLine = indent == .none ? 0 : depth * Self.cm * (indent == .first ? 1 : -1)
            }
            p.left = min(10000, origin - min(0, p.firstLine))
        }
        if changes.contains(\.spacing) || changes.contains(\.height) || changes.contains(\.multiple) {
            p.lineHeight = spacing == .fixed ? height : nil
            switch spacing {
            case .fixed: p.lineMultiple = nil
            case .single: p.lineMultiple = 1
            case .oneHalf: p.lineMultiple = 1.5
            case .double: p.lineMultiple = 2
            case .multiple: p.lineMultiple = multiple
            }
        }
    }
}

struct ParagraphPanel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ParagraphDraft
    @State private var tab = 0
    let target: ParagraphTarget
    let save: (ParagraphDraft) -> Void

    init(target: ParagraphTarget, save: @escaping (ParagraphDraft) -> Void) {
        self.target = target
        self.save = save
        _draft = State(initialValue: ParagraphDraft(target.first))
    }

    private func field<Value>(_ key: WritableKeyPath<ParagraphDraft, Value>) -> Binding<Value> {
        Binding(get: { draft[keyPath: key] }, set: {
            draft[keyPath: key] = $0
            draft.changes.insert(key)
        })
    }

    private func number(_ title: String, _ key: WritableKeyPath<ParagraphDraft, Double>,
                        _ unit: String, _ range: ClosedRange<Double>, _ step: Double) -> some View {
        let value = field(key)
        let bounded = Binding<Double>(get: { value.wrappedValue }, set: {
            if $0.isFinite { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }
        })
        return HStack(spacing: 5) {
            Text(title)
            TextField(title, value: bounded, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden().frame(width: 65)
            Text(unit).foregroundStyle(.secondary)
            Stepper(title, value: bounded, in: range, step: step).labelsHidden()
        }
    }

    private var alignment: some View {
        Picker("对齐", selection: field(\.alignment)) {
            Text("左对齐").tag(SlideParagraph.Alignment.left)
            Text("居中").tag(SlideParagraph.Alignment.center)
            Text("右对齐").tag(SlideParagraph.Alignment.right)
            Text("两端对齐").tag(SlideParagraph.Alignment.justified)
            Text("分散对齐").tag(SlideParagraph.Alignment.distributed)
        }.frame(width: 205)
    }

    private var spacing: some View {
        VStack(alignment: .leading, spacing: 14) {
            alignment
            Divider()
            Text("缩进").fontWeight(.semibold)
            HStack(spacing: 16) {
                number("文本之前", \.left, "厘米", 0...150, 0.1)
                Picker("特殊格式", selection: field(\.indent)) {
                    ForEach(ParagraphDraft.Indent.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(width: 165)
                number("缩进量", \.depth, "厘米", 0...150, 0.1).disabled(draft.indent == .none)
            }
            Divider()
            Text("间距").fontWeight(.semibold)
            HStack(spacing: 32) {
                number("段前", \.before, "pt", 0...1000, 1)
                number("段后", \.after, "pt", 0...1000, 1)
            }
            HStack(spacing: 20) {
                Picker("行距", selection: field(\.spacing)) {
                    ForEach(ParagraphDraft.Spacing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(width: 205)
                if draft.spacing == .fixed { number("行高", \.height, "pt", 1...1000, 1) }
                if draft.spacing == .multiple { number("倍数", \.multiple, "倍", 0.1...10, 0.1) }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("段落").font(.title2.bold())
            Picker("段落选项", selection: $tab) {
                Text("缩进和间距").tag(0)
                Text("换行符和对齐方式").tag(1)
            }.labelsHidden().pickerStyle(.segmented)
            GroupBox {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == 0 { spacing }
                    else {
                        alignment
                        Toggle("允许西文在单词中间换行", isOn: field(\.wrap))
                        Divider()
                        Toggle("自定义默认制表位", isOn: field(\.customTabs))
                        number("制表位间隔", \.tabs, "厘米", 0.04...35, 0.1).disabled(!draft.customTabs)
                    }
                    Spacer(minLength: 0)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).frame(height: 284)
            }
            if target.count > 1 {
                Text("已选 \(target.count) 个段落。显示首段设置，仅将改动的项目应用到各段。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("制表符…") { tab = 1 }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确定") {
                    if !draft.changes.isEmpty { save(draft) }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 635)
    }
}
