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
    @State var tree:MindTree
    @State var selected:UUID
    @State var multi:Set<UUID> = []
    @State var title:String
    @State var editing = false
    @State var input = ""
    @State var undo:[MindTree] = []
    @State var redo:[MindTree] = []
    @State var zoom = 1.0
    @State var dataOpen = false
    @State var source = ""
    @State var message = ""
    @State var revision = 0
    @State var noteOpen = false
    @State var wireBarBottom = false
    @State var wireID:UUID?
    @State var linking:UUID?
    @State var focusLabel = 0
    @State var wireScope = "当前连线"
    @State var note = ""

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
    var scene:MindScene { MindScene(tree,title:title,selected:selected) }
    func update(_ action:(inout MindTree)->Void) {
        var next = tree
        action(&next)
        guard next != tree, next.valid else { return }
        undo.append(tree); if undo.count > 100 { undo.removeFirst() }
        redo = []; tree = next; message = ""; revision += 1
    }
    func style(_ action:(inout MindNodeData)->Void) {
        guard let i = tree.nodes.firstIndex(where:{$0.id == selected}) else { return }
        update { action(&$0.nodes[i]) }
    }
    func restore(_ back:Bool) {
        multi = []
        finish(); wireID = nil; linking = nil
        if back,let old = undo.popLast() { redo.append(tree); tree = old }
        else if !back,let new = redo.popLast() { undo.append(tree); tree = new }
        selected = tree.nodes[0].id; revision += 1
    }
    func edit(_ id:UUID) {
        multi = []
        wireID = nil; linking = nil; finish(); selected = id; input = tree.nodes.first(where:{$0.id == id})?.name ?? ""; editing = true
    }
    func finish() {
        guard editing else { return }
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if !name.isEmpty && name != node.name {
            let size = NodeMetrics.size(name,node:node,root:node.parent == nil)
            style { $0.name = name; $0.contentSize = size }
        }
        editing = false
    }
    func add(_ mode:Int,under parent:UUID? = nil) {
        multi = []
        let target = parent ?? selected
        guard tree.nodes.contains(where:{$0.id == target}) else { return }
        finish()
        var new:UUID?
        update { new = $0.add(target,mode:mode) }
        if let new { selected = new; input = ""; editing = true }
    }
    func remove() {
        if !multi.isEmpty { deleteGroup(); return }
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
        if wireID != nil || linking != nil {
            if event.keyCode == 53 { wireID = nil; linking = nil;return true }
            if event.keyCode == 51 || event.keyCode == 117 { deleteLink();return true }
            if !event.modifierFlags.contains(.command) || event.keyCode != 6 { return false }
        }
        if !multi.isEmpty {
            switch event.keyCode {
            case 53: multi = []; return true
            case 51,117: deleteGroup(); return true
            case 6: break
            default: return false
            }
        }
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
            case 49:return false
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
            fresh.layout = tree.layout; fresh.guided = tree.guided; fresh.theme = tree.theme; fresh.preset = tree.preset
            var remap = [UUID:UUID]()
            var pool = Dictionary(grouping:tree.nodes,by:\.name)
            for i in fresh.nodes.indices.reversed() {
                let n = fresh.nodes[i]
                if var old = pool[n.name]?.popLast() {
                    remap[old.id] = n.id; old.id = n.id; old.parent = n.parent
                    fresh.nodes[i] = old
                }
            }
            fresh.relations = tree.relations?.compactMap { r in
                guard let a = remap[r.from],let b = remap[r.to] else { return nil }
                return MindRelation(id:r.id,from:a,to:b,format:r.format)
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
                    NativeMindPanel(owner:self,size:geo.size)
                        .disabled(dataOpen)
                }.background(Color(nsColor:.underPageBackgroundColor))
                .overlay(alignment:wireBarBottom ? .bottom : .top) {
                    if !multi.isEmpty { groupTools.padding(6) }
                    else if let id = wireID,let f = tree.format(id),!dataOpen {
                        WireBar(owner:self,id:id,format:f,requestFocus:focusLabel).id(id)
                            .padding(6).shadow(radius:2)
                    } else if linking != nil {
                        HStack { Text("请单击另一个节点建立关联，Esc 取消")
                            Button("取消关联") { linking = nil }
                        }.padding(6).background(.regularMaterial,in:RoundedRectangle(cornerRadius:8)).padding(5)
                    }
                }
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
                if wireID != nil { Text("拖动蓝色控制点调整路径 · 双击连线还原路径 · 右键编辑关系文字 · Esc 退出") }
                else if message.isEmpty {
                    Text("空白处拖框多选 · ⇧ 或 ⌘ 点选 · 双击改名 · Tab 子级 · 回车同级 · 空格拖动画布")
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
            Button {
                guard let w = NSApp.keyWindow else { return }
                w.toggleFullScreen(nil)
            } label:{ Image(systemName:"arrow.up.left.and.arrow.down.right") }.help("切换全屏")
            Picker("主题",selection:Binding(get:{tree.theme ?? .classic},set:{ v in
                finish(); update { $0.theme = v }
            })) {
                ForEach(MindTheme.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width:77)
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
            Slider(value:$zoom,in:1...8).frame(width:70)
            Button("\(Int(zoom*100))%") { zoom = 1 }.help("恢复整页")
            Toggle("放映时逐层展开",isOn:Binding(get:{tree.guided},set:{ v in update { $0.guided = v } }))
            Spacer()
            wireMenu
            Button("数据") { multi = []; finish(); wireID = nil; linking = nil; source = tree.source; dataOpen = true }.disabled(dataOpen)
            Button("取消",action:cancel)
            Button("应用",action:save).buttonStyle(.borderedProminent)
        }
    }

    func create(at point:CGPoint) {
        multi = []
        finish()
        var id:UUID?
        update { map in
            id = map.add(map.nodes[0].id,mode:0)
            if let i = map.nodes.firstIndex(where:{$0.id == id}) { map.nodes[i].point = point }
        }
        if let id { selected = id; input = ""; editing = true }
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
                Button("选中全部直接子级",action:selectChildren).disabled(!hasKids)
                Button("从此节点添加关联线") { startLink() }
                if node.parent != nil { Button("编辑上级连线") { selectWire(selected) } }
                Button("复制分支",action:copyBranch)
                Button("粘贴为子级",action:pasteBranch)
                Button("恢复节点自动尺寸") { style { $0.customSize = nil } }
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
                colorMenu("连接线颜色") { c in style { $0.line = c; $0.wire?.color = c } }
                Menu("连接线") {
                    ForEach(WireFormat.kinds,id:\.self) { v in Button(v) { style { $0.path = v; $0.wire?.kind = v } } }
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

extension MindBoard {
    func chooseNodes(_ ids:Set<UUID>,primary:UUID? = nil) {
        finish(); wireID = nil; linking = nil
        let children = ids.subtracting([tree.nodes[0].id])
        if let primary,children.contains(primary) { selected = primary }
        else if !children.contains(selected),let first = tree.nodes.first(where:{children.contains($0.id)}) { selected = first.id }
        multi = children.count > 1 ? children : []
    }
    func selectChildren() {
        if node.folded { style { $0.folded = false } }
        chooseNodes(Set(tree.nodes.filter { $0.parent == selected }.map(\.id)))
    }
    func groupStyle(_ transform:(inout MindNodeData)->Void) {
        let ids = multi
        update { t in
            for i in t.nodes.indices where ids.contains(t.nodes[i].id) { transform(&t.nodes[i]) }
        }
    }
    func groupWire(_ transform:(inout WireFormat)->Void) {
        let ids = multi
        update { t in
            for id in ids {
                guard var f = t.format(id) else { continue }
                transform(&f); t.setWire(id,f)
            }
        }
    }
    func deleteGroup() {
        let ids = multi
        update { t in for id in ids { t.remove(id) } }
        selected = tree.nodes[0].id; multi = []
    }
    var groupTools:some View {
        HStack(spacing:10) {
            Text("已选 \(multi.count) 个节点").fontWeight(.medium)
            colorMenu("背景") { c in groupStyle { $0.fill = c } }
            colorMenu("文字") { c in groupStyle { $0.ink = c } }
            Menu("形状") {
                ForEach(["圆角","方形","胶囊"],id:\.self) { v in Button(v) { groupStyle { $0.shape = v } } }
            }
            Menu("连线") {
                ForEach(WireFormat.kinds,id:\.self) { v in Button(v) { groupWire { $0.kind = v } } }
                Divider()
                Menu("线型") {
                    ForEach(WireFormat.patterns,id:\.self) { v in Button(v) { groupWire { $0.dash = v } } }
                }
                colorMenu("颜色") { c in groupWire { $0.color = c } }
            }
            Button(action:deleteGroup) { Image(systemName:"trash") }.help("删除所选节点，保留未选中的下级")
            Button { multi = [] } label:{ Image(systemName:"xmark") }.help("退出多选")
        }.controlSize(.small).padding(9).background(.regularMaterial,in:RoundedRectangle(cornerRadius:10))
    }
}
