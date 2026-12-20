import SwiftUI
import ImageIO
import AppKit
import UniformTypeIdentifiers

struct AcademicType: Codable, Equatable {
    var columns = 1
    var gap = 18.0
    var width = 100.0
    var vertical = false
    var compact = false
    var special: Bool { columns > 1 || vertical || width != 100 }
    var valid: Bool { (1...3).contains(columns) && (0...200).contains(gap) && (50...200).contains(width) }
}

struct AcademicMaster: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = "学术讲义"
    var background = "FFFFFF"
    var ink = "243344"
    var accent = "8B4035"
    var heading = "Songti SC"
    var body = "PingFang SC"
    var latinHeading = "Georgia"
    var latinBody = "Times New Roman"
    var titleSize = 38.0
    var bodySize = 24.0
    var slots: [Slot] = []
    struct Slot: Codable, Equatable {
        var kind: SlideObject.Kind
        var role: String
        var rect: CGRect
    }
    var valid: Bool {
        [background, ink, accent].allSatisfy { $0.utf8.count == 6 && $0.allSatisfy { $0.isHexDigit } } &&
        [titleSize,bodySize].allSatisfy { (8...200).contains($0) } &&
        slots.allSatisfy { abs($0.rect.origin.x) <= 500 && abs($0.rect.origin.y) <= 500 && (0.00001...500).contains($0.rect.width) && (0.00001...500).contains($0.rect.height) }
    }
    static let roles = ["标题","正文","引文","注释","图片","表格","图形"]
    static func editable(_ o: SlideObject) -> Bool {
        !o.isLocked && o.decorationSource == nil && o.isCourseFooter != true && o.teacherOnly != true && o.kind != .connector
    }
    static func category(_ o: SlideObject, first: Bool) -> String {
        switch o.kind {
        case .text: return o.teachingRole ?? (first ? "标题" : "正文")
        case .image: return "图片"
        case .table: return "表格"
        default: return "图形"
        }
    }
    mutating func capture(_ slide: Slide, canvas: SlideCanvas) {
        slots = []
        var first = true
        for o in slide.objects where Self.editable(o) {
            slots.append(Slot(kind: o.kind, role: Self.category(o, first: first),
                rect: CGRect(x: o.x/canvas.width, y: o.y/canvas.height, width: o.width/canvas.width, height: o.height/canvas.height)))
            if o.kind == .text { first = false }
        }
    }
    func style(_ o: inout SlideObject, role: String) {
        guard o.kind == .text else { return }
        let title = role == "标题"
        o.teachingRole = role
        o.color = title || role == "引文" ? accent : ink
        o.fontSize = title ? titleSize : (role == "注释" ? max(8, bodySize * 0.72) : bodySize)
        o.bold = title
        var layout = o.textLayout ?? .init()
        layout.fontName = title || role == "引文" ? heading : body
        layout.westernFont = title ? latinHeading : latinBody
        o.textLayout = layout
        if var runs = o.textRuns {
            for i in runs.indices {
                runs[i].fontName = layout.fontName
                runs[i].usesSystemFont = false
                runs[i].size = o.fontSize
                runs[i].color = o.color
                if title { runs[i].bold = true }
            }
            o.textRuns = runs
        }
    }
    func apply(_ slide: inout Slide, canvas: SlideCanvas, reset: Bool) {
        slide.masterKey = id
        slide.background = background
        slide.gradient = nil
        var available = slots
        var first = true
        for i in slide.objects.indices {
            var o = slide.objects[i]
            guard Self.editable(o) else { continue }
            var role = Self.category(o, first: first)
            if o.kind == .text { first = false }
            if let k = available.firstIndex(where: { $0.kind == o.kind && $0.role == role }) ?? available.firstIndex(where: { $0.kind == o.kind }) {
                let slot = available.remove(at: k)
                if reset {
                    o.x = slot.rect.minX * canvas.width
                    o.y = slot.rect.minY * canvas.height
                    o.width = max(1, slot.rect.width * canvas.width)
                    o.height = max(1, slot.rect.height * canvas.height)
                    role = slot.role
                }
            }
            style(&o, role: role)
            slide.objects[i] = o
        }
        slide.resolveConnectorAttachments()
    }
}

extension CanvasSnap {
    mutating func applyGrid(_ frame: CGRect, step: Double) {
        guard !frame.isNull, step >= 5 else { return }
        let a = frame.minX + delta.width, b = frame.minY + delta.height
        let gx = (a / step).rounded() * step, gy = (b / step).rounded() * step
        if x == nil && abs(gx-a) <= 4 { delta.width += gx-a; x = gx; xLabel = "网格" }
        if y == nil && abs(gy-b) <= 4 { delta.height += gy-b; y = gy; yLabel = "网格" }
    }
}

struct AcademicGrid: View {
    let step: Double
    let scale: Double
    var body: some View {
        Canvas { ctx, size in
            let unit = max(5, step) * scale
            guard unit > 0.5 else { return }
            for horizontal in [true, false] {
                let length = horizontal ? size.width : size.height
                for i in 0...Int(length / unit) {
                    let v = CGFloat(i) * unit
                    var path = Path()
                    path.move(to: horizontal ? CGPoint(x:v,y:0) : CGPoint(x:0,y:v))
                    path.addLine(to: horizontal ? CGPoint(x:v,y:size.height) : CGPoint(x:size.width,y:v))
                    ctx.stroke(path, with: .color(.blue.opacity(i % 5 == 0 ? 0.30 : 0.13)), lineWidth: 0.6)
                    if i > 0 && i % 5 == 0 && unit > 6 {
                        ctx.draw(Text(String(Int(Double(i)*step))).font(.system(size: 9)).foregroundColor(.blue),
                                 at: horizontal ? CGPoint(x:v,y:8) : CGPoint(x:13,y:v))
                    }
                }
            }
        }
    }
}

enum StudioGeometry {
    // Partition along both shapes' boundaries. Each cell is either wholly in or wholly out.
    static func combine(_ a: SlideObject, _ b: SlideObject, mode: Int) -> [SlideObject] {
        guard (0...3).contains(mode) else { return [] }
        for shape: SlideObject in [a,b] {
            guard shape.kind == SlideObject.Kind.rectangle else { return [] }
            guard shape.presetShape == nil || shape.presetShape == "rect" else { return [] }
            guard (shape.pictureAppearance?.angle ?? 0.0) == 0.0 else { return [] }
            if shape.hollow == true { return [] }
        }
        let xs = Set([a.frame.minX,a.frame.maxX,b.frame.minX,b.frame.maxX]).sorted()
        let ys = Set([a.frame.minY,a.frame.maxY,b.frame.minY,b.frame.maxY]).sorted()
        let group = UUID()
        var result = [SlideObject]()
        for (x,u) in zip(xs,xs.dropFirst()) {
            for (y,v) in zip(ys,ys.dropFirst()) {
                let point = CGPoint(x:(x+u)/2,y:(y+v)/2)
                let left = a.frame.contains(point), right = b.frame.contains(point)
                guard [left || right, left && right, left && !right, left || right][mode] else { continue }
                guard u-x >= 1, v-y >= 1 else { return [] }
                var o = SlideObject(kind: .rectangle, x:x, y:y, width:u-x, height:v-y, color: mode == 3 && right ? b.color : a.color)
                if mode != 3 { o.groupID = group }
                result.append(o)
            }
        }
        return result
    }

    static func curve(_ points: [CGPoint], mode: Int, color: String) -> [SlideObject] {
        guard points.count >= 2 else { return [] }
        var path = points
        if mode == 1 {
            let a = points[0], b = points[1]
            path = [a, CGPoint(x:b.x,y:a.y), b]
        } else if mode == 2 {
            guard points.count == 4 else { return [] }
            path = (0...32).map { i -> CGPoint in
                let t = Double(i)/32, u = 1-t
                let weights = [u*u*u, 3*u*u*t, 3*t*t*u, t*t*t]
                var point = CGPoint.zero
                for k in 0..<4 {
                    point.x += weights[k] * points[k].x
                    point.y += weights[k] * points[k].y
                }
                return point
            }
        }
        let key = UUID()
        return zip(path,path.dropFirst()).compactMap { a,b in
            var part = SlideConnector.object(from:a, to:b, color:color)
            part?.groupID = key
            return part
        }
    }
}

struct StudioStyle: Codable, Identifiable {
    var id = UUID()
    var name: String
    var kind: SlideObject.Kind
    var color: String
    var size: Double
    var bold: Bool
    var layout: SlideTextLayout?
    var options: AcademicType?
    var characters: SlideCharacterStyle?
    var outline: ImportedBorder?
    var shape: String?
    init(_ o: SlideObject, name: String) {
        self.name = name
        kind = o.kind; color = o.color; size = o.fontSize; bold = o.bold
        layout = o.textLayout; options = o.typeOptions; characters = o.characterStyle
        outline = o.outline; shape = o.presetShape
    }
    func apply(_ o: inout SlideObject) {
        guard kind == o.kind else { return }
        o.color = color; o.outline = outline
        if kind == .rectangle { o.presetShape = shape }
        if kind == .text {
            o.textLayout = layout; o.typeOptions = options; o.characterStyle = characters
            o.fontSize = size; o.bold = bold; o.textRuns = nil
        }
    }
}

struct AcademicStudio: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("academic.step") private var gridStep = 20.0
    @AppStorage("academic.grid") private var grid = false
    @AppStorage("academic.styles.v1") private var styleData = Data()
    @AppStorage("academic.library.v1") private var libraryData = Data()
    @State private var draft: Deck
    @State private var master: AcademicMaster
    @State private var ids: Set<UUID>
    @State private var tab = 0
    @State private var scope = 0
    @State private var role = "正文"
    @State private var options = AcademicType()
    @State private var margin = SlideTextLayout.Insets()
    @State private var spacing = 0.0
    @State private var geometry = CGRect.zero
    @State private var angle = 0.0
    @State private var paint = "273B50"
    @State private var styleName = "常用样式"
    @State private var message = ""
    @State private var drawMode = 0
    @State private var points = [CGPoint]()
    @State private var preview: NSImage?
    @State private var revision = 0
    @State private var category = "通用"
    @State private var onlyFavorites = false
    @State private var filter = ""
    let page: Int
    let pages: Set<UUID>
    let commit: (Deck) -> Void
    struct Personal: Codable, Identifiable {
        var id = UUID()
        var master: AcademicMaster
        var group: String
        var favorite = false
    }
    init(initial: Deck, page: Int, selection: Set<UUID>, pages: Set<UUID>, commit: @escaping (Deck) -> Void) {
        self.page = page; self.pages = pages; self.commit = commit
        _draft = State(initialValue: initial)
        _ids = State(initialValue: selection)
        let key = initial.slides[page].masterKey
        _master = State(initialValue: initial.academicMasters?.first(where: { $0.id == key }) ?? AcademicMaster())
    }
    var current: Slide { draft.slides[page] }
    var selected: [SlideObject] { current.objects.filter { ids.contains($0.id) && !$0.isLocked && $0.decorationSource == nil } }
    var styles: [StudioStyle] { (try? JSONDecoder().decode([StudioStyle].self, from: styleData)) ?? [] }
    var library: [Personal] { (try? JSONDecoder().decode([Personal].self, from: libraryData)) ?? [] }
    func store<T: Encodable>(_ items: T) -> Data { (try? JSONEncoder().encode(items)) ?? Data() }
    func reload() {
        guard let o = selected.first else { return }
        geometry = o.frame; angle = o.pictureAppearance?.angle ?? 0
        options = o.typeOptions ?? .init(); margin = o.textLayout?.insets ?? .init()
        spacing = o.characterStyle?.spacing ?? 0; paint = o.color
        role = o.teachingRole ?? (current.objects.first(where: { $0.kind == .text })?.id == o.id ? "标题" : "正文")
    }
    func changed(_ text: String) { message = text; revision += 1 }
    func modify(_ update: (inout SlideObject) -> Void) {
        var slide = current
        let keys = Set(selected.map(\.id))
        guard !keys.isEmpty else { message = "请先勾选可编辑对象"; return }
        for i in slide.objects.indices where keys.contains(slide.objects[i].id) { update(&slide.objects[i]) }
        slide.resolveConnectorAttachments()
        draft.slides[page] = slide
        changed("已更新预览")
    }
    func applyMaster(reset: Bool) {
        guard master.valid else { message = "颜色请填写六位十六进制值，字号须在 8 至 200 之间"; return }
        var list = draft.academicMasters ?? []
        list.removeAll { $0.id == master.id }
        list.append(master)
        draft.academicMasters = list
        let canvas = draft.pageCanvas
        var slides = draft.slides
        var count = 0
        for i in slides.indices {
            let chosen = scope == 2 || (scope == 1 ? pages.contains(slides[i].id) || i == page : i == page)
            let linked = slides[i].masterKey == master.id
            guard chosen || linked else { continue }
            master.apply(&slides[i], canvas: canvas, reset: reset && chosen)
            count += 1
        }
        draft.slides = slides
        reload()
        changed("已同步 \(count) 页。已关联的页面会同步主题。")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("母版、排版与绘图").font(.title2.bold())
                Spacer()
                Text("第 \(page + 1) 页 · 已选 \(selected.count) 个对象").foregroundStyle(.secondary)
            }
            Picker("工具", selection: $tab) {
                ForEach(Array(["母版与主题","文字排版","对象与组合","绘图","样式与模板"].enumerated()), id: \.offset) { i,name in Text(name).tag(i) }
            }.labelsHidden().pickerStyle(.segmented)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading) {
                    previewArea
                    Text(tab == 3 ? "点按预览图设置绘图节点" : "当前页对象").font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(current.objects) { obj in
                                Toggle(isOn: Binding(get: { ids.contains(obj.id) }, set: { on in
                                    if on { ids.insert(obj.id) } else { ids.remove(obj.id) }
                                    reload()
                                })) {
                                    Text(obj.objectName ?? obj.label).lineLimit(1)
                                }.disabled(obj.isLocked || obj.decorationSource != nil)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.frame(width: 372)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch tab {
                        case 0: masters
                        case 1: typography
                        case 2: objects
                        case 3: drawing
                        default: shelves
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                }
            }
            Divider()
            HStack {
                Text(message).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    do { commit(try draft.validated()); dismiss() }
                    catch { message = "请核对对象的尺寸、字号和位置。修改尚未保存。" }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width: 880, height: 610)
        .onAppear { reload() }
        .task(id: revision) {
            let size = draft.pageCanvas
            if let data = ClassroomExport.image(current, images: draft.images, canvas: size, longEdge: 800) {
                preview = NSImage(data: data)
            }
        }
    }
    var previewArea: some View {
        GeometryReader { proxy in
            let canvas = draft.pageCanvas
            let scale = min(proxy.size.width/canvas.width, proxy.size.height/canvas.height)
            ZStack(alignment: .topLeading) {
                if let preview { Image(nsImage: preview).resizable() }
                ForEach(selected) { obj in
                    Rectangle().stroke(Color.accentColor, lineWidth: 1)
                        .frame(width: obj.width*scale,height: obj.height*scale).offset(x:obj.x*scale,y:obj.y*scale)
                }
                if tab == 3 {
                    Path { p in
                        for pt in points {
                            let v = CGPoint(x:pt.x*scale,y:pt.y*scale)
                            if p.isEmpty { p.move(to:v) } else { p.addLine(to:v) }
                        }
                    }.stroke(.orange, lineWidth: 1)
                    ForEach(points.indices, id: \.self) { i in
                        Circle().fill(.orange).frame(width:7,height:7).position(x:points[i].x*scale,y:points[i].y*scale)
                    }
                }
            }.frame(width:canvas.width*scale,height:canvas.height*scale).clipped().contentShape(Rectangle())
            .onTapGesture { pt in
                if tab == 3 && points.count < [128,2,4][drawMode] { points.append(CGPoint(x:pt.x/scale,y:pt.y/scale)) }
            }
        }.frame(height: 218)
    }
    func number<T: BinaryFloatingPoint>(_ title: String, _ value: Binding<T>) -> some View {
        HStack {
            Text(title).lineLimit(1)
            TextField(title, value: Binding<Double>(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = T($0) }), format: .number.precision(.fractionLength(0...2)))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 105)
        }
    }
    func color(_ title: String, _ value: Binding<String>) -> some View {
        HStack {
            RoundedRectangle(cornerRadius: 4).fill(Color(nsColor:Palette.color(value.wrappedValue))).frame(width: 19,height:19)
            TextField(title, text: value).textFieldStyle(.roundedBorder).frame(maxWidth: 95)
        }
    }

    @ViewBuilder var masters: some View {
        HStack {
            Menu("切换母版") {
                ForEach(draft.academicMasters ?? []) { item in Button(item.name) { master = item } }
                Button("新建母版") { master = AcademicMaster() }
                Button("复制为新母版") { master.id = UUID(); master.name += " 副本" }
            }
            TextField("母版名称",text:$master.name)
        }
        HStack { Text("背景"); color("背景",$master.background); Text("正文"); color("正文",$master.ink); Text("强调"); color("强调",$master.accent) }
        HStack { number("标题字号",$master.titleSize); number("正文字号",$master.bodySize) }
        HStack { Text("标题"); TextField("中文字体",text:$master.heading); TextField("西文字体",text:$master.latinHeading) }
        HStack { Text("正文"); TextField("中文字体",text:$master.body); TextField("西文字体",text:$master.latinBody) }
        Divider()
        HStack {
            Button("提取当前页占位框") {
                var updated = master
                updated.capture(current, canvas:draft.pageCanvas)
                master = updated
                message = "已记录各框的位置。应用后保存在文稿中。"
            }
            Text("\(master.slots.count) 个占位框").foregroundStyle(.secondary)
        }
        ForEach(master.slots.indices, id:\.self) { i in
            HStack {
                Text(master.slots[i].role)
                if master.slots[i].kind == .text {
                    Picker("用途",selection:$master.slots[i].role) {
                        ForEach(Array(AcademicMaster.roles.prefix(4)),id:\.self) { Text($0) }
                    }.labelsHidden()
                }
                Spacer()
                Text("\(Int(master.slots[i].rect.width*100))% × \(Int(master.slots[i].rect.height*100))%")
                Button("按框插入") { insertSlot(master.slots[i]) }
            }
        }
        Picker("范围",selection:$scope) {
            Text("本页").tag(0); Text("所选页面").tag(1); Text("全部").tag(2)
        }.pickerStyle(.segmented)
        HStack {
            Button("应用主题") { applyMaster(reset:false) }
            Button("应用并重置版式") { applyMaster(reset:true) }.disabled(master.slots.isEmpty)
            Button("解除本页关联") { draft.slides[page].masterKey = nil; changed("已保留当前外观") }
        }
        Text("同一母版的所有关联页同步字体与颜色。重置版式按用途和同类对象顺序匹配，不删除多余内容。").font(.caption).foregroundStyle(.secondary)
    }
    func insertSlot(_ slot: AcademicMaster.Slot) {
        guard master.valid else { message = "请检查母版参数"; return }
        let c = draft.pageCanvas, r = slot.rect
        var o = SlideObject(x:r.minX*c.width, y:r.minY*c.height, width:max(1,r.width*c.width), height:max(1,r.height*c.height), text:slot.role)
        o.kind = slot.kind
        switch slot.kind {
        case .text: master.style(&o, role:slot.role)
        case .table:
            let cells = (0..<9).map { SlideTable.Cell(row:$0/3,column:$0%3,bold:$0<3) }
            o.table = SlideTable(columns:[1,1,1],rows:[1,1,1],cells:cells)
        case .image:
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            guard let source = CGImageSourceCreateWithURL(url as CFURL,nil),
                  let image = PhotoStorage.thumbnail(source), let data = PhotoStorage.png(image) else {
                message = "图片读取失败"; return
            }
            let key = UUID()
            draft.images[key] = data; o.imageID = key
        case .rectangle: o.color = master.accent
        case .connector: return
        }
        draft.slides[page].objects.append(o)
        ids = [o.id]; reload(); changed("已按母版位置插入对象")
    }
    @ViewBuilder var typography: some View {
        HStack {
            Picker("样式",selection:$role) {
                ForEach(Array(AcademicMaster.roles.prefix(4)),id:\.self) { Text($0) }
            }
            Button("套用母版样式") {
                guard master.valid else { message = "请检查母版参数"; return }
                modify { master.style(&$0,role:role) }
            }
        }
        HStack { number("字距（点）",$spacing); number("字宽 %",$options.width) }
        HStack {
            Picker("分栏",selection:$options.columns) {
                ForEach(1...3,id:\.self) { Text("\($0) 栏").tag($0) }
            }.disabled(options.vertical)
            number("栏间距",$options.gap)
        }
        HStack {
            Toggle("中文竖排",isOn:$options.vertical)
            Toggle("压缩连续标点",isOn:$options.compact)
        }
        Text("文本框内边距（点）").font(.headline)
        HStack { number("左",$margin.left); number("右",$margin.right) }
        HStack { number("上",$margin.top); number("下",$margin.bottom) }
        Button("应用排版与中文换行") { applyText() }.disabled(!selected.contains { $0.kind == .text })
        Divider()
        HStack {
            Button("缩字适应") { modify { if $0.kind == .text { $0 = SlideText.fitImported($0) } } }
            Button("增高至页底以内") {
                let bottom = draft.pageCanvas.height - 8
                modify { o in
                    guard o.kind == .text else { return }
                    while SlideText.isClipped(o) && o.height < min(10000,bottom-o.y) {
                        o.height = min(o.height+12,min(10000,bottom-o.y))
                    }
                }
            }
            Button("拆到续页") { splitText() }.disabled(selected.count != 1)
        }
        Text("竖排按从右向左单区排版。文字输入时使用横排编辑，结束输入后查看排版。").font(.caption).foregroundStyle(.secondary)
    }
    func applyText() {
        guard options.valid, (-40...40).contains(spacing),
              [margin.left,margin.right,margin.top,margin.bottom].allSatisfy({ (0...5000).contains($0) }),
              selected.filter({ $0.kind == .text }).allSatisfy({ $0.width > margin.left + margin.right + (options.vertical ? 0 : Double(options.columns-1)*options.gap) && $0.height > margin.top + margin.bottom })
        else { message = "请检查字宽（50–200%）、字距（±40 点）和剩余栏宽。"; return }
        modify { o in
            guard o.kind == .text else { return }
            var layout = o.textLayout ?? .init()
            layout.insets = margin
            layout.noWrap = false
            layout.paragraphs = o.paragraphStyles.map { p in
                var value = p; value.eastAsianBreak = true; value.breakWords = false; return value
            }
            o.textLayout = layout
            var style = o.characterStyle ?? .init()
            style.spacing = spacing
            o.characterStyle = style
            if var runs = o.textRuns {
                for i in runs.indices {
                    var st = runs[i].characterStyle ?? .init()
                    st.spacing = spacing; runs[i].characterStyle = st
                }
                o.textRuns = runs
            }
            o.typeOptions = options
            if options.vertical { o.typeOptions?.columns = 1 }
        }
    }
    func splitText() {
        guard let o = selected.first, o.kind == .text, let i = current.objects.firstIndex(where: { $0.id == o.id }),
              let split = SlideText.splitOverflow(o, continuationHeight: draft.pageCanvas.height - 48) else {
            message = "请选中一个有文字溢出且能容纳首行的文本框"; return
        }
        var slides = draft.slides
        slides[page].objects[i] = split.first
        let extra = split.continuations.map { object -> Slide in
            var slide = Slide()
            slide.objects = [object]; slide.background = current.background; slide.section = current.section
            slide.masterKey = current.masterKey
            return slide
        }
        slides.insert(contentsOf: extra, at:page+1)
        draft.slides = slides; changed("已生成 \(extra.count) 张续页")
    }
    @ViewBuilder var objects: some View {
        HStack {
            Toggle("标尺与网格",isOn:$grid)
            Stepper("间距 \(Int(gridStep)) 点",value:$gridStep,in:5...100,step:5)
        }
        Divider()
        HStack { number("横坐标",$geometry.origin.x); number("纵坐标",$geometry.origin.y) }
        HStack { number("宽度",$geometry.size.width); number("高度",$geometry.size.height) }
        HStack { number("旋转角度",$angle); color("颜色", $paint) }
        HStack {
            Button("移动到坐标") {
                guard let first = selected.first, abs(geometry.origin.x) <= 10000, abs(geometry.origin.y) <= 10000 else { return }
                modify { $0.x += geometry.origin.x-first.x; $0.y += geometry.origin.y-first.y }
            }
            Button("统一尺寸") {
                guard (1...10000).contains(geometry.width), (1...10000).contains(geometry.height) else { message = "尺寸应在 1 到 10000 之间"; return }
                modify { $0.width = geometry.width; $0.height = geometry.height }
            }
            Button("旋转") {
                guard (-360...360).contains(angle) else { message = "角度须在 ±360° 之间"; return }
                modify { o in var a = o.pictureAppearance ?? .init(); a.angle = angle; o.pictureAppearance = a }
            }
            Button("着色") {
                guard paint.count == 6 && paint.allSatisfy({ $0.isHexDigit }) else { message = "请输入六位色值"; return }
                modify { o in
                    o.color = paint
                    if o.kind == .text { o.formatCharacters(in: []) { $0.color = paint } }
                }
            }
        }
        Divider()
        HStack {
            Button("组合为外层") {
                let newID = UUID()
                let groups = Set(selected.compactMap(\.groupID))
                if current.objects.contains(where: { !ids.contains($0.id) && groups.contains($0.groupID ?? UUID()) }) {
                    message = "请先完整选中已有组合"; return
                }
                modify { o in
                    if let g = o.groupID { o.nestedGroups = (o.nestedGroups ?? []) + [g] }
                    o.groupID = newID
                }
            }.disabled(selected.count < 2)
            Button("解开一层") {
                let groups = Set(selected.compactMap(\.groupID))
                ids = Set(current.objects.filter { obj in obj.groupID.map { groups.contains($0) } ?? false }.map(\.id))
                modify { o in o.groupID = o.nestedGroups?.popLast() }
            }.disabled(selected.compactMap(\.groupID).isEmpty)
        }
        Text("勾选组内对象可单独修改。位置按第一个对象计算位移，批量移动保持相对距离。").font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder var drawing: some View {
        Text("矩形运算").font(.headline)
        HStack {
            ForEach(Array(["联合","相交","剪除","拆分"].enumerated()),id:\.offset) { i,name in
                Button(name) { merge(i) }.disabled(selected.count != 2)
            }
        }
        Text("选择两个未旋转的实心矩形。剪除按对象顺序从底层减去上层。结果由可编辑的矩形分块组成。").font(.caption)
        Divider()
        Picker("线路",selection:$drawMode) {
            Text("折线").tag(0); Text("肘形").tag(1); Text("三次贝塞尔").tag(2)
        }.pickerStyle(.segmented).onChange(of:drawMode) { _,_ in points = [] }
        Text(["逐点设置折线，最多 128 点。","设置起点和终点，先水平后垂直。","依次点起点、两个控制点和终点，生成 32 段可编辑线段。"][drawMode])
        HStack {
            color("线条色",$paint)
            Button("撤销点") { _ = points.popLast() }.disabled(points.isEmpty)
            Button("清空") { points = [] }
            Button("插入线组") {
                guard paint.count == 6 && paint.allSatisfy({ $0.isHexDigit }) else { message = "请输入六位色值"; return }
                let lines = StudioGeometry.curve(points,mode:drawMode,color:paint)
                guard !lines.isEmpty else { message = "请按提示设置不同的节点"; return }
                draft.slides[page].objects += lines
                ids = Set(lines.map(\.id)); points = []; reload(); changed("已插入线组")
            }
        }
    }
    func merge(_ mode: Int) {
        let inputs = selected
        guard inputs.count == 2 else { return }
        let result = StudioGeometry.combine(inputs[0],inputs[1],mode:mode)
        guard !result.isEmpty else { message = "没有可用区域，或所选对象不符合矩形运算条件"; return }
        var slide = current
        let old = Set(inputs.map(\.id))
        guard !slide.objects.contains(where: { o in
            [o.connector?.startAttachment?.objectID,o.connector?.endAttachment?.objectID].compactMap { $0 }.contains(where: { old.contains($0) })
        }) else { message = "请先解除矩形上的连接线"; return }
        slide.objects.removeAll { old.contains($0.id) }
        slide.objects += result
        draft.slides[page] = slide; ids = Set(result.map(\.id)); reload(); changed("已生成 \(result.count) 个可编辑分块")
    }

    @ViewBuilder var shelves: some View {
        Text("对象样式").font(.headline)
        HStack {
            TextField("名称",text:$styleName)
            Button("保存所选样式") {
                if let o = selected.first {
                    styleData = store(styles + [StudioStyle(o,name:styleName)])
                    message = "已保存到本机"
                }
            }.disabled(selected.count != 1)
        }
        ForEach(styles) { item in
            HStack {
                Text(item.name)
                Spacer()
                Button("应用") { modify { item.apply(&$0) } }.disabled(!selected.contains { $0.kind == item.kind })
                Button("删除") { styleData = store(styles.filter { $0.id != item.id }) }
            }
        }
        Divider()
        Text("个人母版库").font(.headline)
        HStack {
            TextField("分类",text:$category)
            Button("收藏当前母版") {
                guard master.valid else { message = "请检查母版设置"; return }
                libraryData = store(library + [Personal(master:master,group:category,favorite:true)])
            }
            Button("导入…") { transfer(false) }
            Button("导出…") { transfer(true) }.disabled(library.isEmpty)
        }
        HStack {
            TextField("搜索名称或分类",text:$filter)
            Toggle("仅收藏",isOn:$onlyFavorites)
        }
        ForEach(library.filter { (!onlyFavorites || $0.favorite) && (filter.isEmpty || ($0.group+$0.master.name).localizedCaseInsensitiveContains(filter)) }) { item in
            HStack {
                Button { var all = library; if let i = all.firstIndex(where: { $0.id == item.id }) { all[i].favorite.toggle(); libraryData = store(all) } }
                label: { Image(systemName:item.favorite ? "star.fill" : "star") }
                Text(item.group + " · " + item.master.name).lineLimit(1)
                Spacer()
                Button("载入") { master = item.master; master.id = UUID(); tab = 0; message = "已载入，请选择应用范围" }
                Button("删除") { libraryData = store(library.filter { $0.id != item.id }) }
            }
        }
        Text("本机样式与母版库独立保存。套用文本样式会统一局部格式。").font(.caption)
    }
    func transfer(_ exporting: Bool) {
        do {
            if exporting {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.json]
                panel.nameFieldStringValue = "KongSlides-母版.json"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try libraryData.write(to:url,options:.atomic)
            } else {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.json]
                guard panel.runModal() == .OK, let url = panel.url else { return }
                guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max) < 2_000_000 else { throw CocoaError(.fileReadTooLarge) }
                var entries = try JSONDecoder().decode([Personal].self,from:Data(contentsOf:url))
                guard entries.allSatisfy({ $0.master.valid }) else { throw CocoaError(.fileReadCorruptFile) }
                for i in entries.indices { entries[i].id = UUID(); entries[i].master.id = UUID() }
                libraryData = store(library + entries)
            }
            message = exporting ? "母版库已导出" : "母版已加入本机模板库"
        } catch { message = error.localizedDescription }
    }
}
