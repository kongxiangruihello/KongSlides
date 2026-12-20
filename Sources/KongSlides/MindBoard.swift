import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MindBoard:View {
    let request:GraphicRequest
    let page:Slide
    let images:[UUID:Data]
    let canvas:SlideCanvas
    let cancel:()->Void
    let apply:(CourseGraphic)throws->Void
    let object:SlideObject
    @State private var tree:MindTree
    @State private var selected:UUID
    @State private var title:String
    @State private var editing = false
    @State private var input = ""
    @State private var undo:[MindTree] = []
    @State private var redo:[MindTree] = []
    @State private var zoom = 1.0
    @State private var dataOpen = false
    @State private var source = ""
    @State private var message = ""
    @AppStorage("mind.input.width") private var inputWidth = 238.0
    @AppStorage("mind.input.height") private var inputHeight = 86.0
    @State private var inputStart:CGRect?
    @State private var fromTop = false
    @State private var nodeStart:CGRect?
    @State private var nodeSize:CGSize?
    @State private var drag:CGPoint?
    @State private var noteOpen = false
    @State private var note = ""

    init(request:GraphicRequest,page:Slide,images:[UUID:Data],canvas:SlideCanvas,cancel:@escaping ()->Void,apply:@escaping (CourseGraphic)throws->Void) {
        self.request = request; self.page = page; self.images = images; self.canvas = canvas
        self.apply = apply; self.cancel = cancel
        let initial = request.original.flatMap { try? MindTree($0) } ?? MindTree(nodes:[MindNodeData(name:"中心主题")])
        _tree = State(initialValue:initial)
        _selected = State(initialValue:initial.nodes[0].id)
        _title = State(initialValue:request.original?.title ?? "")
        let f = min(canvas.width*0.84/960,canvas.height*0.8/540)
        object = page.objects.first(where:{$0.id == request.target}) ?? SlideObject(kind:.image,x:(canvas.width-960*f)/2,y:(canvas.height-540*f)/2,width:960*f,height:540*f)
    }
    var node:MindNodeData { tree.nodes.first(where:{$0.id == selected}) ?? tree.nodes[0] }
    var scene:MindScene {
        var draft = tree
        if let nodeSize,let i = draft.nodes.firstIndex(where:{$0.id == selected}) { draft.nodes[i].customSize = nodeSize }
        return MindScene(draft,title:title,selected:selected)
    }
    var preview:Slide {
        var p = page
        if request.newMind { p.objects.append(object) }
        return p
    }
    func update(_ action:(inout MindTree)->Void) {
        var next = tree
        action(&next)
        guard next != tree, next.valid else { return }
        undo.append(tree); if undo.count > 100 { undo.removeFirst() }
        redo = []; tree = next; message = ""
    }
    func style(_ action:(inout MindNodeData)->Void) {
        guard let i = tree.nodes.firstIndex(where:{$0.id == selected}) else { return }
        update { action(&$0.nodes[i]) }
    }
    func restore(_ back:Bool) {
        finish()
        if back,let old = undo.popLast() { redo.append(tree); tree = old }
        else if !back,let new = redo.popLast() { undo.append(tree); tree = new }
        selected = tree.nodes[0].id
    }
    func edit(_ id:UUID) {
        finish(); selected = id; input = node.name; editing = true
    }
    func finish() {
        guard editing else { return }
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if !name.isEmpty { style { $0.name = name } }
        editing = false
    }
    func add(_ mode:Int) {
        finish()
        var new:UUID?
        update { new = $0.add(selected,mode:mode) }
        if let new { selected = new; input = ""; editing = true }
    }
    func remove() {
        finish()
        guard let parent = node.parent else { return }
        update { $0.remove(selected) }; selected = parent
    }
    func copyBranch() {
        var items = tree.branch(selected)
        guard !items.isEmpty else { return }
        items[0].parent = nil
        guard let bytes = try? JSONEncoder().encode(items) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(bytes,forType:.init("com.kongslides.mindbranch"))
        board.setString(items.map(\.name).joined(separator:"\n"),forType:.string)
    }
    func pasteBranch() {
        guard let data = NSPasteboard.general.data(forType:.init("com.kongslides.mindbranch")),
              let list = try? JSONDecoder().decode([MindNodeData].self,from:data),MindTree(nodes:list).valid else {
            message = "请先复制导图分支。"; return
        }
        var new:UUID?
        update { new = $0.paste(list,under:selected) }
        if let new { selected = new }
    }
    func keys(_ event:NSEvent) -> Bool {
        guard !editing,!noteOpen,!dataOpen else { return false }
        let mods = event.modifierFlags.intersection([.command,.shift,.control,.option])
        if mods.contains(.command) {
            switch event.keyCode {
            case 8: copyBranch()
            case 9: pasteBranch()
            case 6: restore(!mods.contains(.shift))
            default:return false
            }
        } else if mods.isEmpty {
            switch event.keyCode {
            case 48:add(0)
            case 36,76:add(1)
            case 51,117:remove()
            case 53:save()
            case 49:style { $0.folded.toggle() }
            default:return false
            }
        } else { return false }
        return true
    }
    func save() {
        finish()
        guard !dataOpen || source == tree.source else { message = "请先更新或取消右侧数据修改。";return }
        do { try apply(tree.graphic(title)) } catch { message = error.localizedDescription }
    }
    func picture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK,let url = panel.url else { return }
        do { let data = try StudioAsset.read(url).png; style { $0.picture = data } }
        catch { message = error.localizedDescription }
    }
    func importRows() {
        if source == tree.source { dataOpen = false;return }
        do {
            var fresh = try MindTree(CourseGraphic(kind:.mindMap,title:title,source:source))
            fresh.layout = tree.layout; fresh.guided = tree.guided
            var pool = Dictionary(grouping:tree.nodes,by:\.name)
            for i in fresh.nodes.indices.reversed() {
                let n = fresh.nodes[i]
                if var old = pool[n.name]?.popLast() {
                    old.id = n.id; old.parent = n.parent
                    fresh.nodes[i] = old
                }
            }
            update { $0 = fresh }; selected = tree.nodes[0].id; dataOpen = false
        } catch { message = error.localizedDescription }
    }

    var body:some View {
        VStack(spacing:0) {
            header.padding(9)
            Divider()
            HStack(spacing:0) {
                GeometryReader { geo in
                    let fit = min((geo.size.width-28)/canvas.width,(geo.size.height-28)/canvas.height)
                    let scale = max(0.05,fit*zoom)
                    ScrollView([.horizontal,.vertical]) {
                        board(scene,scale)
                            .frame(width:canvas.width*scale,height:canvas.height*scale)
                            .background(.white).shadow(radius:4).padding(12)
                            .frame(minWidth:geo.size.width,minHeight:geo.size.height)
                    }
                }.background(Color(nsColor:.underPageBackgroundColor))
                if dataOpen {
                    Divider()
                    VStack(alignment:.leading) {
                        Text("批量编辑").font(.headline)
                        Text("每行写「节点，上级」。更新时按名称匹配样式，修改名称会重建节点。").font(.caption)
                        TextEditor(text:$source).font(.system(size:14,design:.monospaced))
                        HStack {
                            Button("取消") { dataOpen = false; message = "" }
                            Button("更新导图",action:importRows)
                        }
                    }.padding(14).frame(width:292)
                }
            }
            Divider()
            HStack {
                if message.isEmpty {
                    Text("双击改名 · Tab 子级 · 回车同级 · 空格折叠 · 拖到节点换上级 · 拖到空白自由定位")
                } else { Text(message).foregroundStyle(.red) }
                Spacer()
                Text("\(tree.nodes.count) 个节点")
            }.font(.caption).padding(8)
        }
        .background(EditorKeyMonitor(handle:keys))
        .onAppear {
            if request.newMind { edit(selected) }
            else if let p = request.session.firstPoint,let i = scene.boxes.lastIndex(where:{$0.contains(p)}) { edit(scene.nodes[i].id) }
        }
    }
    var header:some View {
        HStack(spacing:10) {
            Text("思维导图").font(.headline)
            TextField("图题（可选）",text:$title).frame(maxWidth:180)
            Picker("布局",selection:Binding(get:{tree.layout},set:{ value in
                finish()
                update { map in
                    map.layout = value
                    if value != .free { for i in map.nodes.indices { map.nodes[i].point = nil } }
                }
            })) {
                ForEach(MindTree.Layout.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width:112)
            Button { restore(true) } label:{ Image(systemName:"arrow.uturn.backward") }.disabled(undo.isEmpty).help("撤销")
            Button { restore(false) } label:{ Image(systemName:"arrow.uturn.forward") }.disabled(redo.isEmpty).help("重做")
            Slider(value:$zoom,in:1...4).frame(width:80)
            Button("\(Int(zoom*100))%") { zoom = 1 }.help("恢复整页")
            Toggle("放映时逐层展开",isOn:Binding(get:{tree.guided},set:{ v in update { $0.guided = v } }))
            Spacer()
            Button("数据") { finish(); source = tree.source; dataOpen = true }.disabled(dataOpen)
            Button("取消",action:cancel)
            Button("应用",action:save).buttonStyle(.borderedProminent)
        }
    }

    func local(_ p:CGPoint,_ scale:CGFloat) -> CGPoint {
        ChartCoordinates(object).source(CGPoint(x:p.x/scale-object.x,y:p.y/scale-object.y))
    }
    func find(_ p:CGPoint,_ view:MindScene,_ scale:CGFloat) -> UUID? {
        let xy = local(p,scale)
        guard let i = view.boxes.lastIndex(where:{$0.contains(xy)}) else { return nil }
        return view.nodes[i].id
    }
    func drop(_ value:DragGesture.Value,_ view:MindScene,_ scale:CGFloat) {
        drag = nil; finish()
        guard let id = find(value.startLocation,view,scale) else { return }
        selected = id
        if let other = find(value.location,view,scale),other != id {
            var moved = false
            update { moved = $0.move(id,to:other) }
            if !moved { message = "不能将中心主题或上级节点移入其分支。" }
        } else {
            let point = local(value.location,scale)
            update { map in
                if let i = map.nodes.firstIndex(where:{$0.id == id}) {
                    map.nodes[i].point = point
                    if map.layout == .both { map.layout = .free }
                }
            }
        }
    }
    func board(_ view:MindScene,_ scale:CGFloat) -> some View {
        ZStack(alignment:.topLeading) {
            SlideSurface(slide:preview,images:images,canvas:canvas,minds:[object.id:view])
                .contentShape(Rectangle())
                .onTapGesture(count:2,coordinateSpace:.local) { p in
                    if let id = find(p,view,scale) { edit(id) }
                }
                .onTapGesture(coordinateSpace:.local) { p in
                    if let id = find(p,view,scale) {
                        finish(); selected = id
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    } else if editing { finish() } else { save() }
                }
                .gesture(DragGesture(minimumDistance:5).onChanged { v in
                    if let id = find(v.startLocation,view,scale) { finish(); selected = id; drag = v.location }
                }.onEnded { v in drop(v,view,scale) })
            if let drag {
                Text(node.name).lineLimit(1).padding(7).background(.regularMaterial,in:Capsule())
                    .position(drag).allowsHitTesting(false)
            }
            if let i = view.nodes.firstIndex(where:{$0.id == selected}),drag == nil {
                let r = view.boxes[i]
                let localPoint = ChartCoordinates(object).local(CGPoint(x:r.midX,y:r.midY))
                let x = (object.x+localPoint.x)*scale, y = (object.y+localPoint.y)*scale
                let gap = r.height*scale*object.height/1080+27
                if editing {
                    inputBox(CGPoint(x:x,y:y),scale:scale).id(selected)
                } else {
                    nodeHandle(r,scale:scale)
                    floating(view.expandable.contains(selected))
                        .position(x:max(166,min(canvas.width*scale-166,x)),
                                  y:min(canvas.height*scale-22,y-gap < 23 ? y+gap : y-gap))
                }
            }
        }.coordinateSpace(name:"mindBoard").disabled(dataOpen)
    }

    func inputBox(_ center:CGPoint,scale:CGFloat) -> some View {
        let limit = CGSize(width:canvas.width*scale,height:canvas.height*scale)
        let frame = MindResize.input(center: center, preferred:CGSize(width:inputWidth,height:inputHeight),limit:limit)
        let origin = inputStart.map { start in
            fromTop ? CGPoint(x:start.maxX-frame.width,y:start.maxY-frame.height) : start.origin
        } ?? frame.origin
        return MindText(value:$input,done:finish,child:{add(0)},sibling:{add(1)},cancel:{editing = false})
            .padding(.leading,18).padding(.trailing,6).padding(.top,5).padding(.bottom,17)
            .frame(width:frame.width,height:frame.height)
            .background(.background,in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).stroke(Color.accentColor,lineWidth:2))
            .overlay(alignment:.bottomTrailing) { grip(frame,limit,false) }
            .overlay(alignment:.topLeading) { grip(frame,limit,true) }
            .position(x:origin.x+frame.width/2,y:origin.y+frame.height/2)
            .onDisappear { inputStart = nil }
    }
    func grip(_ frame:CGRect,_ limit:CGSize,_ top:Bool) -> some View {
        Image(systemName:top ? "arrow.up.left" : "arrow.down.right")
            .font(.system(size:11,weight:.bold)).foregroundStyle(Color.accentColor)
            .frame(width:19,height:17).contentShape(Rectangle())
            .help("拖动调整输入框宽度和高度，双击恢复默认尺寸")
            .onTapGesture(count:2) { inputWidth = 238; inputHeight = 86 }
            .gesture(DragGesture(minimumDistance:2,coordinateSpace:.named("mindBoard")).onChanged { v in
                let start = inputStart ?? frame
                fromTop = top; inputStart = start
                let size = MindResize.drag(start,by:v.translation,limit:limit,fromTop:top)
                inputWidth = size.width; inputHeight = size.height
            }.onEnded { _ in inputStart = nil })
    }
    func nodeHandle(_ box:CGRect,scale:CGFloat) -> some View {
        let p = ChartCoordinates(object).local(CGPoint(x:box.maxX,y:box.minY))
        return RoundedRectangle(cornerRadius:3).fill(.white)
            .overlay(RoundedRectangle(cornerRadius:3).stroke(Color.accentColor,lineWidth:2))
            .frame(width:11,height:11).padding(5).contentShape(Rectangle())
            .help("拖动调整节点尺寸，双击恢复自动尺寸")
            .onTapGesture(count:2) { style { $0.customSize = nil } }
            .gesture(DragGesture(minimumDistance:2,coordinateSpace:.named("mindBoard")).onChanged { v in
                let start = nodeStart ?? box
                nodeStart = start
                let a = local(v.startLocation,scale), b = local(v.location,scale)
                nodeSize = CGSize(width:min(960,max(24,start.width+2*(b.x-a.x))),
                                  height:min(540,max(16,start.height-2*(b.y-a.y))))
            }.onEnded { _ in
                if let nodeSize { style { $0.customSize = nodeSize } }
                nodeStart = nil; nodeSize = nil
            })
            .position(x:(object.x+p.x)*scale,y:(object.y+p.y)*scale)
    }
    func floating(_ hasKids:Bool) -> some View {
        HStack(spacing:9) {
            Button { edit(selected) } label:{ Image(systemName:"pencil") }.help("编辑节点")
            Button("＋子级") { add(0) }
            Button("同级") { add(1) }.disabled(node.parent == nil)
            Button("上级") { add(2) }
            Button { style { $0.folded.toggle() } } label:{ Image(systemName:node.folded ? "plus.circle" : "minus.circle") }
                .disabled(!hasKids).help("展开或折叠")
            Menu {
                Button("复制分支",action:copyBranch)
                Button("粘贴为子级",action:pasteBranch)
                Button("恢复节点自动尺寸") { style { $0.customSize = nil } }
                Button("恢复输入框默认尺寸") { inputWidth = 238; inputHeight = 86 }
                Button("取消手动定位") { style { $0.point = nil } }
                Divider()
                Menu("字体") {
                    ForEach(["","Songti SC","PingFang SC","Kaiti SC","Helvetica"],id:\.self) { f in
                        Button(f.isEmpty ? "系统字体" : f) { style { $0.font = f } }
                    }
                }
                Menu("字号") {
                    ForEach([12,16,20,24,28,32,40,48],id:\.self) { size in Button("\(size)") { style { $0.size = Double(size) } } }
                }
                Button(node.bold ? "取消加粗" : "加粗") { style { $0.bold.toggle() } }
                colorMenu("背景") { c in style { $0.fill = c } }
                colorMenu("文字") { c in style { $0.ink = c } }
                colorMenu("边框") { c in style { $0.border = c } }
                Button("移除边框") { style { $0.border = nil } }
                Menu("形状") {
                    ForEach(["圆角","方形","胶囊"],id:\.self) { v in Button(v) { style { $0.shape = v } } }
                }
                colorMenu("连接线颜色") { c in style { $0.line = c } }
                Menu("连接线") {
                    ForEach(["曲线","直线","折线"],id:\.self) { v in Button(v) { style { $0.path = v } } }
                }
                Divider()
                Menu("图标") {
                    ForEach(["★","✓","?","!","①","②","③","◆",""],id:\.self) { v in Button(v.isEmpty ? "清除" : v) { style { $0.symbol = v } } }
                }
                Button("插入图片…",action:picture)
                if node.picture != nil { Button("删除图片") { style { $0.picture = nil } } }
                Button("备注…") { note = node.note; noteOpen = true }
            } label:{ Image(systemName:"paintbrush") }.menuStyle(.borderlessButton).frame(width:34).help("样式、图片、备注与分支")
            Button(action:remove) { Image(systemName:"trash") }.disabled(node.parent == nil).help("删除节点，保留下级")
        }.buttonStyle(.borderless).controlSize(.small)
        .padding(.horizontal,12).frame(width:326,height:38)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:10)).shadow(radius:3)
        .popover(isPresented:$noteOpen) {
            VStack {
                Text("节点备注 · 仅编辑时可见")
                TextEditor(text:$note).frame(width:300,height:120)
                Button("保存") { style { $0.note = note }; noteOpen = false }
            }.padding()
        }
    }
    func colorMenu(_ title:String,_ set:@escaping (String)->Void) -> some View {
        Menu(title) {
            ForEach(["203749","286365","AE4939","356A9D","80537C","D09C32","FFFFFF","000000"],id:\.self) { hex in
                Button(["203749":"墨蓝","286365":"青绿","AE4939":"朱红","356A9D":"群青","80537C":"紫","D09C32":"金","FFFFFF":"白","000000":"黑"][hex] ?? hex) { set(hex) }
            }
        }
    }
}

private struct MindText:NSViewRepresentable {
    @Binding var value:String
    let done:()->Void
    let child:()->Void
    let sibling:()->Void
    let cancel:()->Void
    final class Field:NSTextView {
        var owner:MindText?
        override func didChangeText() { super.didChangeText(); owner?.value = string }
        override func keyDown(with event:NSEvent) {
            guard !hasMarkedText(),let owner else { super.keyDown(with:event); return }
            switch event.keyCode {
            case 53:owner.cancel()
            case 48:owner.child()
            case 36,76:
                if event.modifierFlags.contains(.shift) { insertNewline(nil) }
                else if event.modifierFlags.contains(.command) { owner.done() }
                else { owner.sibling() }
            default:super.keyDown(with:event)
            }
        }
    }
    func makeNSView(context:Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let field = Field(frame:NSRect(x:0,y:0,width:220,height:64))
        field.isRichText = false; field.font = .systemFont(ofSize:17)
        field.isHorizontallyResizable = false
        field.minSize = CGSize(width:0,height:30)
        field.isVerticallyResizable = true; field.autoresizingMask = [.width]
        field.textContainer?.widthTracksTextView = true
        field.string = value; field.owner = self
        scroll.documentView = field
        DispatchQueue.main.async { field.window?.makeFirstResponder(field); field.selectAll(nil) }
        return scroll
    }
    func updateNSView(_ view:NSScrollView,context:Context) {
        guard let field = view.documentView as? Field else { return }
        field.owner = self
        if view.contentSize.width > 1 && field.frame.width != view.contentSize.width {
            field.setFrameSize(CGSize(width:view.contentSize.width,height:field.frame.height))
        }
    }
    static func dismantleNSView(_ view:NSScrollView,coordinator:()) { (view.documentView as? Field)?.owner = nil }
}

enum MindResize {
    static func input(center:CGPoint,preferred:CGSize,limit:CGSize) -> CGRect {
        let w = min(limit.width,max(150,preferred.width)), h = min(limit.height,max(58,preferred.height))
        return CGRect(x:max(0,min(limit.width-w,center.x-w/2)),y:max(0,min(limit.height-h,center.y-h/2)),width:w,height:h)
    }
    static func drag(_ start:CGRect,by delta:CGSize,limit:CGSize,fromTop:Bool = false) -> CGSize {
        let roomX = fromTop ? start.maxX : limit.width-start.minX
        let roomY = fromTop ? start.maxY : limit.height-start.minY
        let sign:CGFloat = fromTop ? -1 : 1
        return CGSize(width:min(roomX,max(150,start.width+sign*delta.width)),
                      height:min(roomY,max(58,start.height+sign*delta.height)))
    }
}
