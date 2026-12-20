import SwiftUI
import Observation

struct ChartHit: Equatable {
    var row:Int
    var box:CGRect
    var number:Bool
    var sector:ClosedRange<Double>?
    init(_ row:Int,_ box:CGRect,number:Bool = false,sector:ClosedRange<Double>? = nil) {
        self.row = row; self.box = box; self.number = number; self.sector = sector
    }
    func contains(_ p:CGPoint) -> Bool {
        guard let sector else { return box.contains(p) }
        let dx = p.x-285, dy = p.y-240
        var angle = atan2(Double(dy),Double(dx))
        if angle < Double.pi/2 { angle += 2*Double.pi }
        return dx*dx+dy*dy <= 180*180 && sector.contains(angle)
    }
}

extension CourseGraphic {
    var hierarchy:Bool { [.mindMap,.tree,.lineage].contains(kind) }
    enum Operation {
        case rename(String), number(String), add(child:Bool), remove, attach(Int)
    }

    // Keep parent references tied to the selected row, including duplicate labels.
    func changing(_ index:Int,_ op:Operation) throws -> CourseGraphic {
        var copy = self
        var list = try rows()
        let invalid = Issue(message:"请检查输入，名称不能为空或包含分隔符。")
        if index == -1, case let .rename(title) = op {
            copy.title = title
            _ = try copy.rows()
            return copy
        }
        guard list.indices.contains(index) else { throw invalid }
        var numbers = list.map { String($0.value) }
        if kind == .timeline { numbers = list.map { String(Int($0.value)) } }
        switch op {
        case .rename(let value):
            let name = value.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !name.isEmpty, name.rangeOfCharacter(from:CharacterSet(charactersIn:",，\t\n\r")) == nil else { throw invalid }
            list[index].label = name
        case .number(let value):
            let v = value.trimmingCharacters(in:.whitespacesAndNewlines)
            guard Double(v)?.isFinite == true else { throw Issue(message:"请输入有效数值。") }
            numbers[index] = v
        case .add(let child):
            let parent = hierarchy ? (child || index == 0 ? index : list[index].parent) : nil
            let names = Set(list.map(\.label))
            var name = "新主题", n = 1
            while names.contains(name) { n += 1; name = "新主题\(n)" }
            if kind == .flow {
                list.insert(Row(label:name),at:index+1)
            } else {
                list.append(Row(label:name,parent:parent))
                numbers.append(kind == .timeline ? String(Int(list[index].value)) : "1")
            }
        case .remove:
            guard list.count > 1, !(hierarchy && index == 0) else { throw Issue(message:"请保留中心主题或至少一条数据。") }
            let parent = list[index].parent
            list.remove(at:index)
            numbers.remove(at:index)
            for i in list.indices {
                if list[i].parent == index { list[i].parent = parent }
                if let p = list[i].parent, p > index { list[i].parent = p-1 }
            }
        case .attach(let target):
            guard kind == .mindMap, index > 0, list.indices.contains(target) else { throw invalid }
            var ancestor:Int? = target
            while let a = ancestor {
                if a == index { throw Issue(message:"不能移到自身或下级主题。") }
                ancestor = list[a].parent
            }
            list[index].parent = target
        }
        copy.source = list.indices.map { i -> String in
            let item = list[i]
            if hierarchy {
                if let p = item.parent { return item.label + "," + list[p].label }
                return item.label
            }
            if kind == .flow { return item.label }
            if kind == .timeline { return numbers[i] + "," + item.label }
            return item.label + "," + numbers[i]
        }.joined(separator:"\n")
        let checked = try copy.rows()
        if hierarchy && checked.map(\.parent) != list.map(\.parent) {
            throw Issue(message:"同名上级会改变分支关系，请先区分上级名称。")
        }
        return copy
    }
}

@Observable final class ChartSession {
    var draft:CourseGraphic
    var hits:[ChartHit] = []
    var active:ChartHit?
    var input = ""
    var error = ""
    var history:[CourseGraphic] = []
    var future:[CourseGraphic] = []
    var firstPoint:CGPoint?
    private var initial = ""
    init(_ original:CourseGraphic?) { draft = original ?? CourseGraphic() }
    func select(_ hit:ChartHit?) {
        active = nil
        error = ""
        guard let hit, let rows = try? draft.rows() else { return }
        if hit.row == -1 { input = draft.title }
        else if rows.indices.contains(hit.row) {
            let row = rows[hit.row]
            input = hit.number ? (draft.kind == .timeline ? String(Int(row.value)) : String(row.value)) : row.label
        } else { return }
        initial = input
        active = hit
    }
    func change(_ row:Int,_ operation:CourseGraphic.Operation) -> Bool {
        do {
            let new = try draft.changing(row,operation)
            if draft != new {
                history.append(draft)
                if history.count > 100 { history.removeFirst() }
                future.removeAll()
                draft = new
                hits = []
            }
            select(nil)
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    @discardableResult func finish() -> Bool {
        guard let h = active, initial != input else { select(nil); return true }
        return change(h.row,h.number ? .number(input) : .rename(input))
    }
    func undo() {
        guard let previous = history.popLast() else { return }
        select(nil); future.append(draft); draft = previous; hits = []
    }
    func redo() {
        guard let next = future.popLast() else { return }
        select(nil); history.append(draft); draft = next; hits = []
    }
    func pick(_ p:CGPoint) {
        let hit = hits.first { $0.contains(p) }
        guard finish(), !hits.isEmpty else { return }
        select(hit)
    }
}

struct ChartCoordinates {
    let rect:CGRect
    let content:CGRect
    let rotation:CGFloat
    let sx:CGFloat
    let sy:CGFloat
    init(_ object:SlideObject) {
        rect = CGRect(origin:.zero,size:object.frame.size)
        content = object.pictureCrop?.imageRect(inside:rect) ?? rect
        rotation = CGFloat(object.pictureAppearance?.clockwiseRadians ?? 0)
        sx = object.pictureAppearance?.flipHorizontal == true ? -1 : 1
        sy = object.pictureAppearance?.flipVertical == true ? -1 : 1
    }
    func source(_ local:CGPoint) -> CGPoint {
        let delta = CGPoint(x:local.x-rect.midX,y:rect.midY-local.y).applying(CGAffineTransform(rotationAngle:rotation))
        let x = delta.x*sx+rect.midX
        let y = delta.y*sy+rect.midY
        return CGPoint(x:(x-content.minX)*960/content.width,y:(y-content.minY)*540/content.height)
    }
    func local(_ p:CGPoint) -> CGPoint {
        let x = content.minX+p.x*content.width/960
        let y = content.minY+p.y*content.height/540
        let d = CGPoint(x:(x-rect.midX)*sx,y:(y-rect.midY)*sy).applying(CGAffineTransform(rotationAngle:-rotation))
        return CGPoint(x:rect.midX+d.x,y:rect.midY-d.y)
    }
}

struct DirectChartLayer:View {
    @Bindable var model:ChartSession
    let object:SlideObject
    let scale:CGFloat
    @FocusState private var focus:Bool
    @State private var drag:CGPoint?
    func source(_ point:CGPoint) -> CGPoint {
        ChartCoordinates(object).source(CGPoint(x:point.x/scale-object.x,y:point.y/scale-object.y))
    }
    func center(_ h:ChartHit) -> CGPoint {
        let p = ChartCoordinates(object).local(CGPoint(x:h.box.midX,y:h.box.midY))
        return CGPoint(x:(p.x+object.x)*scale,y:(p.y+object.y)*scale)
    }
    var body:some View {
        GeometryReader { geo in
            ZStack(alignment:.topLeading) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(coordinateSpace:.local) { p in model.pick(source(p)) }
                    .gesture(DragGesture(minimumDistance:5)
                        .onChanged { v in
                            if model.draft.kind == .mindMap { drag = v.location }
                        }.onEnded { v in
                            drag = nil
                            guard model.draft.kind == .mindMap,
                                  let a = model.hits.first(where:{$0.contains(source(v.startLocation))}),a.row > 0,
                                  let b = model.hits.first(where:{$0.contains(source(v.location))}),b.row >= 0,
                                  a.row != b.row, model.finish() else { return }
                            _ = model.change(a.row,.attach(b.row))
                        })
                if let drag {
                    Circle().fill(Color.accentColor).frame(width:12,height:12).position(drag).allowsHitTesting(false)
                }
                if let hit = model.active {
                    let c = center(hit)
                    let width = min(250,max(140,geo.size.width-12))
                    editor(hit)
                        .frame(width:width)
                        .position(x:max(width/2+3,min(geo.size.width-width/2-3,c.x)),
                                  y:max(40,min(geo.size.height-48,c.y+(hit.row >= 0 ? 15 : 0))))
                        .id("\(hit.row)-\(hit.number)-\(hit.box.midX)-\(hit.box.midY)")
                }
            }
        }
    }

    @ViewBuilder func editor(_ hit:ChartHit) -> some View {
        VStack(spacing:4) {
            HStack(spacing:4) {
                TextField(hit.number ? "数值" : (hit.row == -1 ? "标题" : "名称"),text:$model.input)
                    .textFieldStyle(.roundedBorder).focused($focus)
                    .onSubmit { model.finish() }
                    .onExitCommand { model.select(nil) }
                Button { model.finish() } label:{ Image(systemName:"checkmark") }.help("确认修改")
                Button { model.select(nil) } label:{ Image(systemName:"xmark") }.help("放弃本次输入")
            }
            if hit.row >= 0 {
                HStack(spacing:6) {
                    if model.draft.hierarchy {
                        Button("＋子级") { add(hit,true) }
                        if hit.row > 0 { Button("＋同级") { add(hit,false) } }
                    } else {
                        Button("＋添加") { add(hit,false) }
                    }
                    if hit.row > 0 || !model.draft.hierarchy {
                        Button("删除",role:.destructive) { _ = model.change(hit.row,.remove) }
                    }
                }.controlSize(.small)
            }
        }
        .padding(7).background(.regularMaterial,in:RoundedRectangle(cornerRadius:9))
        .overlay(RoundedRectangle(cornerRadius:9).stroke(Color.accentColor,lineWidth:1.5))
        .shadow(radius:4)
        .onAppear { focus = true }
    }
    func add(_ hit:ChartHit,_ child:Bool) {
        guard model.finish() else { return }
        _ = model.change(hit.row,.add(child:child))
    }
}
