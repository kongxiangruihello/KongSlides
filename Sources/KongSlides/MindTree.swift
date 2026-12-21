import AppKit
import Foundation

struct MindNodeData: Codable, Equatable, Identifiable {
    var id = UUID()
    var parent:UUID?
    var name:String
    var note = ""
    var symbol = ""
    var picture:Data?
    var point:CGPoint?
    var customSize:CGSize?
    var contentSize:CGSize?
    var folded = false
    var bold = false
    var font = ""
    var size = 20.0
    var fill:String?
    var ink = "FFFFFF"
    var border:String?
    var line:String?
    var shape = "圆角"
    var path = "曲线"
}

struct MindTree: Codable, Equatable {
    enum Layout:String, CaseIterable, Codable {
        case both = "左右发散", right = "向右", left = "向左", down = "上下层级", org = "组织结构", fish = "鱼骨图", free = "自由布局"
    }
    var nodes:[MindNodeData]
    var layout = Layout.both
    var guided = false
    var theme:MindTheme?
    init(nodes:[MindNodeData]) { self.nodes = nodes }
    init(_ graphic:CourseGraphic) throws {
        if let tree = graphic.mind, tree.source == graphic.source, tree.valid { self = tree; return }
        let rows = try graphic.rows()
        let ids = rows.map { _ in UUID() }
        nodes = rows.enumerated().map { i,r in MindNodeData(id:ids[i],parent:r.parent.map { ids[$0] },name:r.label) }
    }
    var valid:Bool {
        guard !nodes.isEmpty, nodes[0].parent == nil, Set(nodes.map(\.id)).count == nodes.count,
              nodes.allSatisfy({ ($0.contentSize.map { (24...960).contains($0.width) && (16...540).contains($0.height) } ?? true) && ($0.customSize.map { (24...960).contains($0.width) && (16...540).contains($0.height) } ?? true) && (8...72).contains($0.size) && ($0.point?.x.isFinite ?? true) && ($0.point?.y.isFinite ?? true) }) else { return false }
        return branch(nodes[0].id).count == nodes.count
    }
    var source:String {
        let names = Dictionary(nodes.map { ($0.id,$0.name.replacingOccurrences(of:"\n",with:" ").replacingOccurrences(of:",",with:"、").replacingOccurrences(of:"，",with:"、").replacingOccurrences(of:"\t",with:" ")) },uniquingKeysWith:{ a,_ in a })
        return nodes.map { n in
            let name = names[n.id] ?? ""
            if let p = n.parent { return name+","+(names[p] ?? "") }
            return name
        }.joined(separator:"\n")
    }
    func graphic(_ title:String) -> CourseGraphic {
        var graphic = CourseGraphic(kind:.mindMap,title:title,source:source)
        graphic.mind = self
        return graphic
    }
    func branch(_ id:UUID) -> [MindNodeData] {
        guard let node = nodes.first(where:{$0.id == id}) else { return [] }
        let groups = Dictionary(grouping:nodes,by:\.parent)
        var result = [node], seen:Set<UUID> = [id], i = 0
        while i < result.count {
            let children = groups[result[i].id] ?? []
            for child in children where seen.insert(child.id).inserted { result.append(child) }
            i += 1
        }
        return result
    }
    mutating func unfold(_ id:UUID) {
        if let i = nodes.firstIndex(where:{$0.id == id}) { nodes[i].folded = false }
    }
    @discardableResult mutating func add(_ id:UUID,mode:Int) -> UUID? {
        guard let i = nodes.firstIndex(where:{$0.id == id}) else { return nil }
        let parent = mode == 0 ? id : nodes[i].parent
        let node = MindNodeData(parent:parent ?? (mode == 1 ? id : nil),name:"新主题")
        if mode == 2 { nodes[i].parent = node.id; nodes.insert(node,at:i) }
        else {
            nodes.append(node)
            if let p = node.parent { unfold(p) }
        }
        return node.id
    }
    mutating func remove(_ id:UUID) {
        guard let p = nodes.first(where:{$0.id == id})?.parent else { return }
        for i in nodes.indices where nodes[i].parent == id { nodes[i].parent = p }
        nodes.removeAll { $0.id == id }
    }
    @discardableResult mutating func move(_ id:UUID,to parent:UUID) -> Bool {
        guard let i = nodes.firstIndex(where:{$0.id == id}),i > 0,nodes.contains(where:{$0.id == parent}),
              !branch(id).contains(where:{$0.id == parent}) else { return false }
        nodes[i].parent = parent; nodes[i].point = nil; unfold(parent)
        return true
    }
    @discardableResult mutating func paste(_ list:[MindNodeData],under id:UUID) -> UUID? {
        guard !list.isEmpty,nodes.contains(where:{$0.id == id}),MindTree(nodes:list).valid else { return nil }
        let ids = Dictionary(uniqueKeysWithValues:list.map { ($0.id,UUID()) })
        for var item in list {
            item.id = ids[item.id]!
            item.parent = item.parent.flatMap { ids[$0] } ?? id
            item.point = nil
            nodes.append(item)
        }
        unfold(id)
        return ids[list[0].id]
    }
    func asset(title:String) throws -> StudioAsset {
        let scene = MindScene(self,title:title)
        return try StudioAsset.make(size:CGSize(width:960,height:540)) { cg,_ in scene.draw(cg) }
    }
}

struct MindScene {
    let title:String
    let layout:MindTree.Layout
    let theme:MindTheme
    var nodes:[MindNodeData] = []
    var boxes:[CGRect] = []
    var parents:[Int?] = []
    var branches:[Int] = []
    var expandable = Set<UUID>()
    var selected:UUID?
    var focused:UUID?
    init(_ tree:MindTree,title:String,selected:UUID? = nil,focus:UUID? = nil) {
        self.title = title; layout = tree.layout; theme = tree.theme ?? .classic; self.selected = selected; focused = focus
        guard let root = tree.nodes.first(where:{$0.id == focus}) ?? tree.nodes.first else { return }
        let children = Dictionary(grouping:tree.nodes,by:\.parent)
        nodes = [root]; parents = [nil]; branches = [0]
        var rows = [CourseGraphic.Row(label:root.name)]
        var i = 0, seen:Set<UUID> = [root.id]
        while i < nodes.count {
            let node = nodes[i], kids = children[node.id] ?? []
            if !kids.isEmpty { expandable.insert(node.id) }
            if !node.folded {
                for kid in kids where seen.insert(kid.id).inserted {
                    let branch = i == 0 ? nodes.count : branches[i]
                    branches.append(branch)
                    parents.append(i); nodes.append(kid)
                    let level = rows[i].level+1
                    rows.append(.init(label:kid.name,parent:i,level:level))
                }
            }
            i += 1
        }
        let top = title.isEmpty ? 524.0 : 450.0
        if layout == .both || layout == .free {
            boxes = CourseGraphic.mindLayout(rows).map { n in
                let f = top/450.0
                return CGRect(x:n.box.minX,y:n.box.minY*f,width:n.box.width,height:n.box.height*f)
            }
        } else {
            let vertical = layout == .down || layout == .org
            let depth = (rows.last?.level ?? 0)+1
            var weights = Array(repeating:0,count:nodes.count)
            for j in nodes.indices.reversed() {
                weights[j] = max(weights[j],1)
                if let p = parents[j] { let w = weights[j]; weights[p] += w }
            }
            var offsets = Array(repeating:0,count:nodes.count)
            let lane = (vertical ? 916 : top-26)/Double(weights[0])
            let step = (vertical ? top-20 : 920)/Double(depth)
            for j in nodes.indices {
                let offset = parents[j].map { offsets[$0] } ?? 0
                offsets[j] = offset
                if let p = parents[j] { offsets[p] += weights[j] }
                let cross = (Double(offset)+Double(weights[j])/2)*lane
                let along = (Double(rows[j].level)+0.5)*step
                var x = vertical ? 22+cross : (layout == .left ? 940-along : 20+along)
                var y = vertical ? top-10-along : top-13-cross
                let w = min(210,(vertical ? lane : step)*0.82)
                let h = min(62,(vertical ? step : lane)*0.76)
                if layout == .fish {
                    if j == 0 { y = top/2 }
                    else { x += (abs(y-top/2)/top-0.25)*step*0.32 }
                }
                boxes.append(CGRect(x:x-w/2,y:y-h/2,width:w,height:h))
            }
        }
        for j in nodes.indices {
            if let size = nodes[j].contentSize, nodes[j].customSize == nil {
                let old = boxes[j]
                let w = min(old.width*1.08,size.width), h = min(old.height*1.15,size.height)
                boxes[j] = CGRect(x:old.midX-w/2,y:old.midY-h/2,width:w,height:h)
            }
        }
        if focus == nil {
            for j in nodes.indices {
                if nodes[j].point != nil || nodes[j].customSize != nil {
                    let p = nodes[j].point ?? CGPoint(x:boxes[j].midX,y:boxes[j].midY)
                    if let size = nodes[j].customSize { boxes[j].size = size }
                    let w = boxes[j].width,h = boxes[j].height
                    boxes[j].origin = CGPoint(x:max(0,min(960-w,p.x-w/2)),y:max(0,min(540-h,p.y-h/2)))
                }
            }
        }
    }

    func tint(_ i:Int) -> String {
        let colors = theme.colors
        return nodes[i].fill ?? (i == 0 ? theme.root : colors[(branches[i]-1)%colors.count])
    }

    func draw(_ cg:CGContext,only:Int? = nil) {
        cg.saveGState()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:cg,flipped:false)
        defer { NSGraphicsContext.restoreGraphicsState(); cg.restoreGState() }
        func color(_ i:Int) -> String { tint(i) }
        func text(_ name:String,_ r:CGRect,_ font:NSFont,_ ink:String) {
            guard r.width > 0,r.height > 0 else { return }
            let lines = name.components(separatedBy:"\n").map { NSAttributedString(string:$0,attributes:[.font:font,.foregroundColor:Palette.color(ink)]) }
            let width = lines.map { $0.size().width }.max() ?? 0
            let h = font.pointSize*1.25, height = h*CGFloat(lines.count)
            let factor = min(1,r.width/max(width,1),r.height/max(1,height))
            cg.saveGState(); cg.translateBy(x:r.midX,y:r.midY); cg.scaleBy(x:factor,y:factor)
            for (j,line) in lines.enumerated() {
                line.draw(at:CGPoint(x:-line.size().width/2,y:height/2-h*CGFloat(j+1)))
            }
            cg.restoreGState()
        }
        if only == nil {
        cg.setFillColor(NSColor.white.cgColor)
        cg.fill(CGRect(x:0,y:0,width:960,height:540))
        if !title.isEmpty { text(title,CGRect(x:30,y:460,width:900,height:65),.systemFont(ofSize:28,weight:.semibold),"203749") }
        cg.setLineCap(.round)
        if layout == .fish, let first = boxes.first {
            cg.setStrokeColor(Palette.color("526B73").cgColor); cg.setLineWidth(4)
            cg.move(to:CGPoint(x:first.midX,y:first.midY)); cg.addLine(to:CGPoint(x:935,y:first.midY)); cg.strokePath()
        }
        for j in nodes.indices.dropFirst() {
            guard let p = parents[j] else { continue }
            let a = boxes[p], b = boxes[j], n = nodes[j]
            cg.setLineWidth(p == 0 ? 3 : 1.7)
            cg.setStrokeColor(Palette.color(n.line ?? color(j)).cgColor)
            let vertical = layout == .down || layout == .org
            let mx = (a.midX+b.midX)/2, my = (a.midY+b.midY)/2
            let t = CGPoint(x:b.midX,y:b.midY)
            cg.move(to:CGPoint(x:a.midX,y:a.midY))
            if layout == .fish && p == 0 {
                cg.move(to:CGPoint(x:b.midX-min(75,b.width*0.6),y:a.midY)); cg.addLine(to:t)
            } else if n.path == "直线" || layout == .fish { cg.addLine(to:t) }
            else {
                let c = vertical ? CGPoint(x:a.midX,y:my) : CGPoint(x:mx,y:a.midY)
                let d = vertical ? CGPoint(x:b.midX,y:my) : CGPoint(x:mx,y:b.midY)
                if layout == .org || n.path == "折线" { cg.addLine(to:c); cg.addLine(to:d); cg.addLine(to:t) }
                else { cg.addCurve(to:t,control1:c,control2:d) }
            }
            cg.strokePath()
        }
        }
        let indices = only.map { $0..<($0+1) } ?? nodes.indices
        for j in indices {
            let n = nodes[j]
            let r = boxes[j]
            let radius = n.shape == "方形" ? 0 : min(min(r.width,r.height)/2,n.shape == "胶囊" ? 100 : 10)
            let path = CGPath(roundedRect:r,cornerWidth:radius,cornerHeight:radius,transform:nil)
            cg.addPath(path); cg.setFillColor(Palette.color(color(j)).cgColor); cg.fillPath()
            if n.border != nil || selected == n.id {
                cg.addPath(path); cg.setStrokeColor(Palette.color(selected == n.id ? "5D9DDE" : (n.border ?? "FFFFFF")).cgColor)
                cg.setLineWidth(selected == n.id ? 4 : 2); cg.strokePath()
            }
            var bounds = r.insetBy(dx:min(8,r.width*0.08),dy:min(4,r.height*0.08))
            if let data = n.picture, let image = SlideDrawing.picture(data) {
                let side = min(bounds.height,bounds.width*0.36)
                let ratio = min(side/CGFloat(image.width),side/CGFloat(image.height))
                let w = CGFloat(image.width)*ratio, h = CGFloat(image.height)*ratio
                cg.draw(image,in:CGRect(x:bounds.minX,y:r.midY-h/2,width:w,height:h))
                bounds = bounds.divided(atDistance:side+2,from:.minXEdge).remainder
            }
            let size = max(8,min(72,n.size+(j == 0 ? 3 : 0)))
            let face = NSFont(name:n.font,size:size) ?? NSFont.systemFont(ofSize:size,weight:.medium)
            let font = n.bold ? (NSFont(descriptor:face.fontDescriptor.withSymbolicTraits(.bold),size:size) ?? NSFont.boldSystemFont(ofSize:size)) : face
            let prefix = n.symbol.isEmpty ? "" : n.symbol+" "
            let label = n.contentSize == nil ? n.name : NodeMetrics.wrap(n.name,font:font,width:max(20,bounds.width))
            text(prefix+label+(n.folded && expandable.contains(n.id) ? " ＋" : ""),bounds,font,n.ink)
        }
    }
}

struct LessonMind {
    var tree:MindTree
    var title:String
    var selected:UUID?
    var focus:UUID?
    init?(_ graphic:CourseGraphic) {
        guard graphic.kind == .mindMap,let source = try? MindTree(graphic) else { return nil }
        tree = source; title = graphic.title
        if tree.guided { for i in tree.nodes.indices { tree.nodes[i].folded = true } }
    }
    var scene:MindScene { MindScene(tree,title:title,selected:selected,focus:focus) }
    mutating func choose(_ id:UUID) {
        guard let i = tree.nodes.firstIndex(where:{$0.id == id}) else { return }
        selected = id
        if tree.nodes.contains(where:{$0.parent == id}) { tree.nodes[i].folded.toggle() }
    }
    mutating func zoom() {
        guard let selected else { return }
        focus = selected
        tree.unfold(selected)
    }
    mutating func reset(_ folded:Bool) {
        selected = nil; focus = nil
        for i in tree.nodes.indices { tree.nodes[i].folded = folded }
    }
}
