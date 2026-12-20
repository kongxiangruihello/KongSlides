import SwiftUI
import AppKit

struct GraphicRequest: Identifiable {
    let id = UUID()
    let page: UUID
    var target: UUID? = nil
    var original: CourseGraphic? = nil
    let session:ChartSession
    var newMind = false
    init(page:UUID,target:UUID? = nil,original:CourseGraphic? = nil) {
        self.page = page; self.target = target; self.original = original
        self.session = ChartSession(original)
    }
}

extension SlideObject {
    var canEditGraphic: Bool {
        kind == .image && graphicData != nil && !isLocked && decorationSource == nil && movie == nil
    }
}

extension Deck {
    func applyingGraphic(_ graphic: CourseGraphic, to request: GraphicRequest) throws -> (Deck,UUID) {
        let conflict = CourseGraphic.Issue(message:"页面或图表已更改，请关闭窗口后重新选择。")
        guard let page = slides.firstIndex(where: { $0.id == request.page }) else { throw conflict }
        var result = self
        let key = UUID()
        let index: Int
        if let target = request.target {
            guard let i = slides[page].objects.firstIndex(where: { $0.id == target }),
                  slides[page].objects[i].canEditGraphic,
                  slides[page].objects[i].graphicData == request.original else { throw conflict }
            index = i
        } else {
            let scale = min(pageCanvas.width*0.84/960,pageCanvas.height*0.8/540)
            let w = 960*scale, h = 540*scale
            index = slides[page].objects.count
            result.slides[page].objects.append(SlideObject(kind:.image,x:(pageCanvas.width-w)/2,y:(pageCanvas.height-h)/2,width:w,height:h,imageID:key))
        }
        let asset = try graphic.asset()
        var object = result.slides[page].objects[index]
        let oldTitle = object.graphicData?.title
        if request.target == nil || object.objectName == nil || object.objectName == oldTitle || object.objectName == object.graphicData?.kind.rawValue {
            object.objectName = graphic.title.isEmpty ? graphic.kind.rawValue : graphic.title
        }
        object.imageID = key
        object.vectorPDF = asset.pdf
        object.graphicData = graphic
        result.images[key] = asset.png
        result.slides[page].objects[index] = object
        return (try result.validated(),object.id)
    }
}

struct GraphicEditor: View {
    @Environment(\.dismiss) private var dismiss
    let request: GraphicRequest
    let live: ((StudioAsset) -> Void)?
    let cancel: (() -> Void)?
    let apply: (CourseGraphic) throws -> Void
    @Bindable private var model:ChartSession
    @State private var preview: NSImage?
    @State private var problem = ""
    @State private var errorMessage = ""
    @State private var drafts: [CourseGraphic.Kind:CourseGraphic] = [:]
    @FocusState private var editing: Bool

    init(request:GraphicRequest, live:((StudioAsset)->Void)? = nil, cancel:(()->Void)? = nil, apply:@escaping (CourseGraphic) throws -> Void) {
        self.live = live
        self.cancel = cancel
        self.request = request
        self.apply = apply
        self.model = request.session
    }

    private func render() {
        errorMessage = ""
        do {
            var hits:[ChartHit] = []
            let asset = try model.draft.asset(hit:{ hits.append($0) })
            model.hits = hits
            if let p = model.firstPoint {
                model.firstPoint = nil
                model.pick(p)
            }
            preview = NSImage(data:asset.png)
            if preview != nil { live?(asset) }
            problem = preview == nil ? "无法生成预览" : ""
        } catch {
            model.hits = []
            preview = nil
            problem = error.localizedDescription
        }
    }

    private var kind: Binding<CourseGraphic.Kind> {
        Binding(get:{ model.draft.kind },set:{ next in
            guard model.draft.kind != next else { return }
            drafts[model.draft.kind] = model.draft
            if let saved = drafts[next] { model.draft = saved; return }
            let statistics: Set<CourseGraphic.Kind> = [.bar,.line,.pie]
            let branches: Set<CourseGraphic.Kind> = [.tree,.lineage,.mindMap]
            let reuse = (statistics.contains(next) && statistics.contains(model.draft.kind)) ||
                        (branches.contains(next) && branches.contains(model.draft.kind))
            let generic = model.draft.title == model.draft.kind.rawValue || model.draft.title == "示例数据"
            model.draft = CourseGraphic(kind:next,title:generic ? next.rawValue : model.draft.title,source:reuse ? model.draft.source : next.sample)
        })
    }

    var body: some View {
        Group {
            if live != nil { inlinePanel } else { insertionPanel }
        }
        .onAppear { render(); editing = live == nil }
        .onChange(of:model.draft) { _,_ in model.select(nil); render() }
    }

    private var inlinePanel: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Text("图上编辑").font(.headline)
                Spacer()
                Button("撤销") { model.undo() }.disabled(model.history.isEmpty)
                    .keyboardShortcut("z",modifiers:.command)
                Button("重做") { model.redo() }.disabled(model.future.isEmpty)
                    .keyboardShortcut("z",modifiers:[.command,.shift])
            }
            Text(model.draft.kind == .mindMap ? "点节点改名或增删，拖到另一节点可更改上级。" : "点图中文字或数据直接修改。下方可批量编辑。")
                .font(.callout).foregroundStyle(.secondary)
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.red) }
            Picker("类型",selection:kind) {
                ForEach(CourseGraphic.Kind.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
            }
            TextField("标题",text:$model.draft.title).textFieldStyle(.roundedBorder).disabled(model.active != nil)
            Text(model.draft.kind.hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            TextEditor(text:$model.draft.source).font(.system(size:15,design:.monospaced))
                .focused($editing).padding(6).background(Color(nsColor:.textBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius:6).stroke(Color.secondary.opacity(0.3)))
                .accessibilityLabel("图表数据").disabled(model.active != nil)
            if !problem.isEmpty || !errorMessage.isEmpty {
                Text(problem.isEmpty ? errorMessage : problem).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true)
            } else {
                Text("页面实时预览，点“应用”保存本次修改。").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("还原") { model.draft = request.original ?? CourseGraphic(); drafts = [:] }
                Spacer()
                Button("取消") { cancel?() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    do { if model.finish() { try apply(model.draft) } } catch { errorMessage = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(preview == nil)
            }
        }.padding(16).frame(width:320)
    }

    private var insertionPanel: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(request.target == nil ? "插入图表与图示" : "编辑图表与图示").font(.title2.bold())
            Picker("类型",selection:kind) {
                ForEach(CourseGraphic.Kind.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
            }.pickerStyle(.segmented)
            HStack(spacing:20) {
                VStack(alignment:.leading,spacing:10) {
                    TextField("标题",text:$model.draft.title).textFieldStyle(.roundedBorder)
                    Text(model.draft.kind.hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    TextEditor(text:$model.draft.source).font(.system(size:15,design:.monospaced))
                        .focused($editing).padding(6).background(Color(nsColor:.textBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius:6).stroke(Color.secondary.opacity(0.3)))
                        .accessibilityLabel("图表数据")
                    HStack {
                        Button("填入示例") { model.draft.source = model.draft.kind.sample }
                        Spacer()
                        Button("还原") { model.draft = request.original ?? CourseGraphic(); drafts = [:] }
                    }
                }.frame(width:310)
                VStack(alignment:.leading,spacing:12) {
                    Text("页面预览").font(.headline)
                    ZStack {
                        Color.white
                        if let preview {
                            Image(nsImage:preview).resizable().scaledToFit()
                        } else {
                            Text(problem).foregroundStyle(Color.black).padding(20)
                        }
                    }.aspectRatio(16.0/9,contentMode:.fit)
                    Text("保存为 .kongslides 可继续双击编辑。PPTX 中显示为图片。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(width:464)
            }.frame(height:344)
            Divider()
            HStack {
                Text(errorMessage).foregroundStyle(.red).lineLimit(2)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.target == nil ? "插入" : "应用") {
                    do { try apply(model.draft); dismiss() }
                    catch { errorMessage = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(preview == nil)
            }
        }.padding(22).frame(width:850)
    }
}

struct GraphicCanvasDraft {
    var slide: Slide
    var images: [UUID:Data]
    init?(page:Slide, images:[UUID:Data], request:GraphicRequest, asset:StudioAsset) {
        guard request.page == page.id,
              let index = page.objects.firstIndex(where: { $0.id == request.target && $0.canEditGraphic }) else { return nil }
        self.slide = page
        self.images = [:]
        for object in page.objects {
            if let key = object.imageID { self.images[key] = images[key] }
        }
        let key = UUID()
        slide.objects[index].imageID = key
        slide.objects[index].vectorPDF = asset.pdf
        self.images[key] = asset.png
    }
}
