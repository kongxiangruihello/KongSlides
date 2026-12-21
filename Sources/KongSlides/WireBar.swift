import SwiftUI
import AppKit

extension MindBoard {
    func selectWire(_ id:UUID,label:Bool = false) {
        finish(); multi = []; linking = nil; wireID = id; wireScope = "当前连线"
        focusLabel = label ? focusLabel+1 : 0
    }
    func startLink() {
        finish(); multi = []; wireID = nil; linking = selected
    }
    func completeLink(_ target:UUID) {
        guard let from = linking,from != target else { return }
        let r = MindRelation(from:from,to:target)
        update { $0.relations = ($0.relations ?? [])+[r] }
        selectWire(r.id,label:true)
    }
    func deleteLink() {
        guard let id = wireID else { return }
        update { $0.relations?.removeAll { $0.id == id } }
        wireID = nil
    }
    func resetWire(_ id:UUID) {
        guard var f = tree.format(id) else { return }
        f.pins = [:]; f.curve = 0.5
        update { $0.setWire(id,f) }
    }
    var wireMenu:some View {
        Menu("连线") {
            Button("从选中节点添加关联线",action:startLink)
            Button("编辑上级连线") { selectWire(selected) }.disabled(node.parent == nil)
            Divider()
            Menu("主干与分支风格") {
                ForEach(WirePreset.allCases,id:\.self) { p in
                    Button(p.rawValue) { finish(); update { $0.usePreset(p) } }
                }
            }
            Button("整理全部连线（清除手动路径）") { finish(); update { $0.tidyWires() } }
        }.fixedSize().disabled(dataOpen)
    }
}

struct WireBar:View {
    var owner:MindBoard
    let id:UUID
    let format:WireFormat
    let requestFocus:Int
    @FocusState var typing:Bool
    @State private var details = false
    @State private var grouping = false
    var isLink:Bool { owner.tree.relations?.contains { $0.id == id } == true }
    func change(_ modify:(inout WireFormat)->Void,local:Bool = false,merge:Bool = false) {
        guard var f = owner.tree.format(id) else { return }
        modify(&f)
        let count = owner.undo.count
        let version = owner.revision
        let oldest = owner.undo.first
        owner.update { $0.setWire(id,f,scope:local ? "当前连线" : owner.wireScope) }
        if merge && grouping && version != owner.revision && owner.undo.count > 0 {
            if owner.undo.count > count { owner.undo.removeLast() }
            else if count == 100,let oldest,owner.undo.first != oldest { owner.undo.removeLast(); owner.undo.insert(oldest,at:0) }
        }
        grouping = merge
    }
    func binding(_ key:WritableKeyPath<WireFormat,String>) -> Binding<String> {
        Binding(get:{ format[keyPath:key] },set:{ value in change({ $0[keyPath:key] = value },local:key == \.label,merge:key == \.label) })
    }
    func choices(_ title:String,_ key:WritableKeyPath<WireFormat,String>,_ options:[String]) -> some View {
        Picker(title,selection:binding(key)) {
            ForEach(options,id:\.self) { Text($0).tag($0) }
        }
    }
    var weight:Double {
        if let w = format.width { return w }
        var depth = 1
        var parent = owner.tree.nodes.first(where:{$0.id == id})?.parent
        while let p = parent,let next = owner.tree.nodes.first(where:{$0.id == p})?.parent,depth < 4 { depth += 1; parent = next }
        return format.weight(depth)
    }
    var ink:Binding<Color> {
        Binding(get:{ Color(nsColor:Palette.color(format.color ?? owner.scene.wireKeys.first(where:{$0.id == id}).map { owner.scene.tint($0.b) } ?? "286365")) },set:{ value in
            guard let c = NSColor(value).usingColorSpace(.sRGB) else { return }
            let hex = [c.redComponent,c.greenComponent,c.blueComponent].map { String(format:"%02X",Int((min(1,max(0,$0))*255).rounded())) }.joined()
            change { $0.color = hex }
        })
    }
    func slider(_ title:String,_ value:Double,_ range:ClosedRange<Double>,_ step:Double,_ suffix:String,_ set:@escaping (inout WireFormat,Double)->Void) -> some View {
        HStack {
            Text(title).frame(width:54,alignment:.leading)
            Slider(value:Binding(get:{value},set:{ n in change({ set(&$0,n) },merge:true) }),in:range,step:step,onEditingChanged:{ _ in grouping = false })
            Text(String(format:"%g",value)+suffix).monospacedDigit().frame(width:60,alignment:.trailing)
        }
    }
    var properties:some View {
        VStack(spacing:12) {
            choices("线型",\.dash,WireFormat.patterns)
            HStack {
                choices("起点",\.start,WireFormat.tips)
                choices("终点",\.end,WireFormat.tips)
            }
            slider("粗细",weight,0.5...12,0.5," 磅") { $0.width = $1 }
            slider("透明度",((1-format.alpha)*100).rounded(),0...100,1,"%") { $0.alpha = 1-$1/100 }
            slider("曲率",(format.curve*100).rounded(),0...100,1,"%") { $0.curve = $1 }.disabled(format.elbow || format.kind == "直线")
            slider("圆角",format.radius,0...40,1,"") { $0.radius = $1 }.disabled(format.kind != "圆角折线")
            HStack {
                Button("自动粗细") { change { $0.width = nil } }
                Button("分支颜色") { change { $0.color = nil } }
                Button("恢复路径") { owner.resetWire(id) }
            }
        }.padding(16).frame(width:340)
    }
    var body:some View {
        HStack(spacing:8) {
            Text(isLink ? "关联线" : "分支线").fontWeight(.medium)
            Picker("范围",selection:owner.$wireScope) {
                ForEach(isLink ? ["当前连线","全部"] : ["当前连线","当前分支","同级","全部"],id:\.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width:100).help("先选范围，再修改样式")
            choices("路径",\.kind,WireFormat.kinds).labelsHidden().frame(width:108)
            ColorPicker("颜色",selection:ink,supportsOpacity:false).labelsHidden()
            Button("线型与端点") { details.toggle() }.popover(isPresented:$details) { properties }
            TextField("关系文字",text:binding(\.label)).focused($typing).frame(minWidth:86,maxWidth:200)
                .onSubmit { typing = false; grouping = false }
                .onChange(of:typing) { _,_ in grouping = false }
            if isLink { Button(action:owner.deleteLink) { Image(systemName:"trash") }.help("删除关联线") }
            Button { owner.wireBarBottom.toggle() } label:{ Image(systemName:owner.wireBarBottom ? "arrow.up.to.line" : "arrow.down.to.line") }.help("移到画布另一侧")
            Button { owner.wireID = nil } label:{ Image(systemName:"xmark") }
        }.controlSize(.small).padding(.horizontal,12).padding(.vertical,7)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:9))
        .onAppear { if requestFocus > 0 { typing = true } }
        .onChange(of:requestFocus) { _,_ in typing = true }
    }
}
