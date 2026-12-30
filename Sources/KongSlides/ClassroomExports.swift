import AppKit
import PDFKit
import SwiftUI

struct ExportReceipt: Identifiable {
    var id = UUID()
    let url: URL
    var success = true
    var report: [String] = []
    var audit: PowerPointAudit?
}

struct PowerPointAudit {
    struct Difference: Identifiable {
        let id: UUID
        let number: Int
        let detail: String
    }

    var checkedPages: Int?
    var summary: String
    var differences: [Difference] = []
}

enum ClassroomExport {
    static func checkPowerPoint(_ expected: Deck, at url: URL) -> PowerPointAudit {
        do {
            let actual = try PowerPoint.read(url, prepareImage: { $0 }).deck
            let summary = actual.slides.count == expected.slides.count
                ? "页数、内容与主要版式属性已回读核对。"
                : "页数有差异：原有 \(expected.slides.count)，读回 \(actual.slides.count)。"
            func kinds(_ slide: Slide) -> [SlideObject.Kind: Int] {
                Dictionary(grouping: slide.objects.filter { $0.decorationSource == nil }, by: \.kind).mapValues(\.count)
            }
            var differences: [PowerPointAudit.Difference] = []
            for (index, pages) in zip(expected.slides, actual.slides).enumerated() {
                var flags: [String] = []
                if pages.0.speakerNotes != pages.1.speakerNotes { flags.append("讲稿") }
                if pages.0.isBackup != pages.1.isBackup { flags.append("备用页标记") }
                if kinds(pages.0) != kinds(pages.1) { flags.append("可编辑对象数量") }
                if pages.1.importReport?.diagnostics.contains(where: { $0.impact == .pageUnavailable }) == true {
                    flags.append("整页未能读回")
                }
                func content(_ page: Slide) -> [SlideObject] {
                    page.objects.filter { $0.decorationSource == nil }
                }
                let before = content(pages.0), after = content(pages.1)
                if before.filter({ $0.hasRenderedText }).map(\.text) != after.filter({ $0.hasRenderedText }).map(\.text) {
                    flags.append("正文")
                }
                if before.compactMap({ $0.table?.cells.map(\.text) }) != after.compactMap({ $0.table?.cells.map(\.text) }) {
                    flags.append("表格内容")
                }
                let images = before.compactMap { $0.imageID.flatMap { expected.images[$0] } }
                let restored = after.compactMap { $0.imageID.flatMap { actual.images[$0] } }
                if images != restored { flags.append("图片或资源关系") }
                if before.compactMap(\.movie) != after.compactMap(\.movie) { flags.append("视频或资源关系") }
                if pages.0.background.uppercased() != pages.1.background.uppercased() || pages.0.gradient != pages.1.gradient {
                    flags.append("页面背景")
                }
                var moved = false, typography = false, effects = false
                for (a, b) in zip(before, after) where a.kind == b.kind {
                    if abs(a.x - b.x) > 0.1 || abs(a.y - b.y) > 0.1 ||
                        abs(a.width - b.width) > 0.1 || abs(a.height - b.height) > 0.1 { moved = true }
                    if a.kind == .text {
                        if abs(a.fontSize - b.fontSize) > 0.05 || a.bold != b.bold ||
                            a.color.uppercased() != b.color.uppercased() || a.textLayout?.anchor != b.textLayout?.anchor ||
                            (a.textLayout?.fontName != nil && a.textLayout?.fontName != b.textLayout?.fontName) {
                            typography = true
                        }
                        if let layout = a.textLayout {
                            for (lhs, rhs) in zip(layout.paragraphs, b.textLayout?.paragraphs ?? []) {
                                if lhs.alignment != rhs.alignment || lhs.bullet != rhs.bullet ||
                                    abs(lhs.left - rhs.left) > 0.1 || abs(lhs.firstLine - rhs.firstLine) > 0.1 ||
                                    abs(lhs.before - rhs.before) > 0.05 || abs(lhs.after - rhs.after) > 0.05 ||
                                    abs((lhs.lineHeight ?? 0) - (rhs.lineHeight ?? 0)) > 0.05 ||
                                    abs((lhs.lineMultiple ?? 0) - (rhs.lineMultiple ?? 0)) > 0.001 { typography = true }
                            }
                        }
                    }
                    if a.pictureCrop != b.pictureCrop || a.pictureAppearance != b.pictureAppearance ||
                        a.presetShape != b.presetShape || a.outline != b.outline ||
                        a.hollow != b.hollow ||
                        abs((a.cornerRadius ?? -1) - (b.cornerRadius ?? -1)) > 0.001 { effects = true }
                }
                if moved { flags.append("位置或尺寸") }
                if typography { flags.append("字体或段落") }
                if effects { flags.append("裁剪、旋转或形状") }
                if !flags.isEmpty {
                    differences.append(.init(id: pages.0.id, number: index + 1, detail: flags.joined(separator: "、")))
                }
            }
            for (index, slide) in expected.slides.enumerated().dropFirst(actual.slides.count) {
                differences.append(.init(id: slide.id, number: index + 1, detail: "没有对应的导出页"))
            }
            return .init(checkedPages: actual.slides.count, summary: summary, differences: differences)
        } catch {
            return .init(summary: "PPTX 已写入，但回读未完成：\(error.localizedDescription)")
        }
    }

    static func compatibilityCopy(_ deck: Deck, sources: [String], replacement: String?, flatten: Set<UUID>) throws -> Deck {
        var output = deck
        if let replacement {
            for name in sources { SlideFonts.replace(name, with: replacement, in: &output) }
        }
        for index in output.slides.indices where flatten.contains(output.slides[index].id) {
            let slide = output.slides[index]
            guard let data = image(slide, images: output.images, canvas: output.pageCanvas) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let id = UUID()
            output.images[id] = data
            let canvas = deck.pageCanvas
            output.slides[index].objects = [SlideObject(kind: .image, x: 0, y: 0, width: canvas.width,
                                                       height: canvas.height, imageID: id)]
        }
        output.courseFooter = nil
        return try output.validated()
    }

    static func image(_ slide: Slide, images: [UUID: Data], canvas: SlideCanvas, longEdge: Double = 1920, cache: SlideImageCache? = nil) -> Data? {
        let scale = longEdge / max(canvas.width, canvas.height)
        guard let context = CGContext(data: nil, width: max(1, Int(canvas.width * scale)),
                                      height: max(1, Int(canvas.height * scale)), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        SlideDrawing.draw(slide, images: images, in: context, canvas: canvas, cachedPicture: cache.map { store in
            { data, id in store.picture(data, id: id, thumbnail: true) }
        })
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

struct ExportReceiptView: View {
    let receipt: ExportReceipt
    let openPage: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(receipt.success ? "文件已保存" : "写入未完成",
                  systemImage: receipt.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.title2.bold())
            Text(receipt.url.lastPathComponent).font(.headline)
            Text(receipt.url.deletingLastPathComponent().path).font(.caption).textSelection(.enabled)
            if let audit = receipt.audit {
                if let count = audit.checkedPages {
                    Text("已检查 \(count) 页").font(.headline)
                }
                Text(audit.summary).foregroundStyle(.secondary)
                if !audit.differences.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(audit.differences) { item in
                                Button {
                                    openPage(item.id)
                                    dismiss()
                                } label: {
                                    Label("导出第 \(item.number) 页 · \(item.detail)", systemImage: "arrow.up.right.square")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.link)
                            }
                        }
                    }.frame(maxHeight: 228)
                } else if audit.checkedPages != nil {
                    Text("已核对的内容和版式属性未发现差异。").foregroundStyle(.secondary)
                }
            }
            if !receipt.report.isEmpty {
                ScrollView {
                    Text(receipt.report.joined(separator: "\n")).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 220)
            }
            HStack {
                Spacer()
                Button(receipt.success ? "在 Finder 中显示" : "打开目标文件夹") {
                    if receipt.success { NSWorkspace.shared.activateFileViewerSelecting([receipt.url]) }
                    else { NSWorkspace.shared.open(receipt.url.deletingLastPathComponent()) }
                }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 500)
    }
}

struct ClassroomCompatibilityView: View {
    let deck: Deck
    let apply: ([String], String?, Set<UUID>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sources = Set<String>()
    @State private var flattened = Set<UUID>()
    @State private var replacement = ""
    private var fonts: [String] { SlideFonts.requested(in: deck) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("教室兼容 PPTX 副本").font(.title2.bold())
            Text("勾选教室电脑可能缺少的字体，或选出需要保留原样的页面。选中的页面会转成图片。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                List(fonts, id: \.self, selection: $sources) { font in
                    Text(SlideFonts.named(font, size: 12) == nil ? "\(font) · 本机缺少" : font).tag(font)
                }
                List(Array(deck.slides.enumerated()), id: \.element.id, selection: $flattened) { index, slide in
                    Text("\(index + 1)  \(slide.title)").tag(slide.id)
                }
            }
            HStack {
                TextField("副本使用的替代字体", text: $replacement).disabled(sources.isEmpty)
                if !sources.isEmpty && !replacement.isEmpty && !hasFont { Text("本机未找到该字体").foregroundStyle(.orange) }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("选择保存位置…") {
                    apply(sources.sorted(), sources.isEmpty ? nil : replacement, flattened)
                    dismiss()
                }.disabled((sources.isEmpty && flattened.isEmpty) || (!sources.isEmpty && !hasFont))
            }
        }.padding(20).frame(width: 695, height: 370)
    }

    private var hasFont: Bool { !replacement.isEmpty && SlideFonts.named(replacement, size: 12) != nil }
}

enum ClassroomPerformance {
    static func measure(_ deck: Deck) throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let native = directory.appendingPathComponent("benchmark.kongslides")
        let pptx = directory.appendingPathComponent("benchmark.pptx")
        var time = OpenTiming.now
        try SlidesDocument(deck: deck).writeNative(to: native)
        let save = OpenTiming.now - time
        time = OpenTiming.now
        let read = try SlidesDocument.readNative(native).deck
        if let first = read.slides.first {
            _ = ClassroomExport.image(first, images: read.images, canvas: read.pageCanvas, longEdge: 960)
        }
        let firstFrame = OpenTiming.now - time
        time = OpenTiming.now
        let sample = Array(read.slides.prefix(30))
        for page in sample { _ = ClassroomExport.image(page, images: read.images, canvas: read.pageCanvas, longEdge: 960) }
        let turns = OpenTiming.now - time
        time = OpenTiming.now
        try PowerPoint.write(read, to: pptx)
        let export = OpenTiming.now - time
        func ms(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }
        return "\(read.slides.count) 页，\(read.images.count) 张素材\n原生读取与首帧渲染：\(ms(firstFrame)) ms\n连续渲染 \(sample.count) 页：\(ms(turns)) ms\n原生保存：\(ms(save)) ms\n另存 PPTX：\(ms(export)) ms"
    }
}

struct PerformanceBenchmarkView: View {
    let deck: Deck
    @Environment(\.dismiss) private var dismiss
    @State private var result = ""
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("长课件性能测量").font(.title2.bold())
            Text("用当前课件测量磁盘读写、首帧和连续页面渲染。").font(.caption)
            Text(result).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                if running { ProgressView().controlSize(.small) }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("测量当前课件") { measure() }.disabled(running)
            }
        }.padding(20).frame(width: 450)
    }

    private func measure() {
        running = true
        Task {
            defer { running = false }
            do { result = try await Task.detached(priority: .utility) { try ClassroomPerformance.measure(deck) }.value }
            catch { result = error.localizedDescription }
        }
    }
}

struct StudentHandoutPreview: View {
    let deck: Deck
    let format: TeachingPDF.Format
    let save: (Data) -> Void
    var exportDual: ((TeachingPDF.Format, Bool) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var formatOverride: TeachingPDF.Format?
    @State private var hideTeacher = true
    @State private var includeBackups = false
    @State private var preview: Data?
    @State private var previewKey: Int?
    private var activeFormat: TeachingPDF.Format {
        let candidate = formatOverride ?? format
        return candidate == .teacher ? .studentThree : candidate
    }
    private var requestKey: Int {
        activeFormat.slidesPerPage * 10 + (hideTeacher ? 2 : 0) + (includeBackups ? 1 : 0)
    }
    private var currentPreview: Data? { previewKey == requestKey ? preview : nil }
    @State private var failure: String?
    @State private var selectedPage = 0
    @State private var fitPage = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text("学生配布稿预览").font(.title2.bold())
                Picker("每页版式", selection: Binding(
                    get: { activeFormat },
                    set: { formatOverride = $0 }
                )) {
                    ForEach(TeachingPDF.Format.studentFormats, id: \.self) { item in
                        Text(item.shortTitle).tag(item)
                    }
                }
                .frame(width: 170)
                Spacer()
                Toggle("隐藏答案页与教师批注", isOn: $hideTeacher)
                Toggle("包含备用页", isOn: $includeBackups)
            }
            if let preview = currentPreview, let pdf = PDFDocument(data: preview) {
                pdfPreview(pdf).id(preview)
            } else if let failure { Text(failure).frame(maxHeight: .infinity) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack {
                if let exportDual {
                    Button("一键双出（学生版 + 教师讲稿）…") {
                        exportDual(activeFormat, includeBackups)
                        dismiss()
                    }
                    .disabled(currentPreview == nil)
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("导出预览中的 PDF…") {
                    if let preview = currentPreview { save(preview); dismiss() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(currentPreview == nil)
            }
        }
        .padding(16).frame(width: 790, height: 600)
        .task(id: requestKey) { await render() }
    }

    private func pdfPreview(_ pdf: PDFDocument) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let total = deck.slides.count {
                    (includeBackups || !$0.isBackup) && (!hideTeacher || $0.teacherOnly != true)
                }
                Text("\(hideTeacher ? "隐藏教师内容后" : "当前配布稿") · \(activeFormat.shortTitle) · \(total) 张幻灯片 / \(pdf.pageCount) 页 PDF")
                    .font(.headline)
                Spacer()
                Button("适合页面") { fitPage = true }.tint(fitPage ? .accentColor : .secondary)
                Button("100%") { fitPage = false }.tint(!fitPage ? .accentColor : .secondary)
            }
            HStack(spacing: 12) {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(0..<pdf.pageCount, id: \.self) { index in
                            if let page = pdf.page(at: index) {
                                Button { selectedPage = index } label: {
                                    VStack {
                                        Image(nsImage: page.thumbnail(of: NSSize(width: 100, height: 130), for: .mediaBox))
                                            .resizable().scaledToFit().frame(width: 88, height: 110)
                                        Text("第 \(index + 1) 页").font(.caption)
                                    }.padding(4).background(index == selectedPage ? Color.accentColor.opacity(0.22) : .clear,
                                                             in: .rect(cornerRadius: 4))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }.frame(width: 115)
                Divider()
                HandoutPDFView(document: pdf, index: selectedPage, fitPage: fitPage)
            }
        }
    }

    private func render() async {
        preview = nil
        failure = nil
        selectedPage = 0
        let key = requestKey
        let hidden = hideTeacher
        let backups = includeBackups
        let input = deck
        let outputFormat = activeFormat
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
                defer { try? FileManager.default.removeItem(at: url) }
                let copy = input.studentCopy(hideTeacherContent: hidden, includeBackups: backups)
                let sourceNumbers = Dictionary(uniqueKeysWithValues: input.slides.enumerated().map { ($0.element.id, $0.offset + 1) })
                try TeachingPDF.write(copy, format: outputFormat, includeBackups: backups, sourcePageNumbers: sourceNumbers, includeTeacherContent: !hidden, to: url)
                return try Data(contentsOf: url)
            }.value
            if !Task.isCancelled { preview = data; previewKey = key }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct HandoutPDFView: NSViewRepresentable {
    let document: PDFDocument
    let index: Int
    let fitPage: Bool

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document == nil { view.document = document }
        if let target = view.document?.page(at: index), view.currentPage !== target { view.go(to: target) }
        if fitPage {
            view.autoScales = true
        } else {
            view.autoScales = false
            view.scaleFactor = 1
        }
    }
}
