import AppKit
import QuartzCore

enum WirePreset:String,Codable,CaseIterable {
    case classic = "经典彩色", academic = "极简学术", ink = "宋韵水墨", office = "现代商务", logic = "逻辑分析", tree = "自然树形"
    func base(_ level:Int) -> WireFormat {
        var f = WireFormat()
        let tier = max(0,min(3,level-1))
        switch self {
        case .classic: break
        case .academic: f.color = "505760"; f.width = 1.2; f.kind = "直线"
        case .ink: f.color = ["202F32","3A5255","506D70","637B7C"][tier]; f.alpha = 0.94-Double(tier)*0.08; f.kind = "贝塞尔"
        case .office: f.color = "356189"; f.kind = "圆角折线"; f.radius = 12
        case .logic: f.kind = "直线"; f.end = "箭头"
        case .tree: f.kind = "渐细分支"; f.curve = 0.68
        }
        return f
    }
}

struct WireFormat:Codable,Equatable {
    static let kinds = ["曲线","贝塞尔","直线","折线","圆角折线","渐细分支","弧线","反向弧线","S 形曲线","斜折线"]
    static let patterns = ["实线","虚线","点线","长虚线","点划线","双点划线"]
    static let tips = ["无","圆点","箭头","菱形","方块"]
    var kind = "曲线"
    var color:String?
    var width:Double?
    var alpha = 1.0
    var curve = 0.5
    var radius = 8.0
    var dash = "实线"
    var start = "无", end = "无"
    var label = ""
    var pins:[String:CGPoint] = [:]
    var manual:Bool { !pins.isEmpty }
    var elbow:Bool { kind == "折线" || kind == "圆角折线" }
    func weight(_ depth:Int) -> Double { min(12,max(0.5,width ?? [4.0,2.5,1.8,1.2][max(0,min(3,depth-1))])) }
    func styled(like other:WireFormat) -> WireFormat {
        var x = other; x.label = label; x.pins = pins; return x
    }
}

struct MindRelation:Identifiable,Equatable,Codable {
    var id = UUID()
    let from:UUID, to:UUID
    var format = WireFormat(kind:"贝塞尔",color:"98603B",width:1.8,dash:"虚线",end:"箭头")
}

extension MindTree {
    func format(_ id:UUID) -> WireFormat? {
        if let link = relations?.first(where:{ $0.id == id }) { return link.format }
        guard let n = nodes.first(where:{$0.id == id}),n.parent != nil else { return nil }
        if let f = n.wire { return f }
        var depth = 1, parent = n.parent
        while let p = parent,depth < 4,let next = nodes.first(where:{$0.id == p})?.parent { depth += 1; parent = next }
        return defaultWire(n,preset,layout,depth)
    }
    mutating func setWire(_ id:UUID,_ f:WireFormat,scope:String = "当前连线") {
        if let i = relations?.firstIndex(where:{$0.id == id}) {
            relations?[i].format = f
            if scope == "当前连线" { return }
        }
        if scope == "当前连线",let i = nodes.firstIndex(where:{$0.id == id}) { nodes[i].wire = f; return }
        let root = relations?.first(where:{$0.id == id})?.to ?? id
        let ids = scope == "当前分支" ? Set(branch(root).map(\.id)) : [root]
        let parent = nodes.first(where:{$0.id == root})?.parent
        for i in nodes.indices where nodes[i].parent != nil {
            let n = nodes[i]
            guard scope == "全部" || ids.contains(n.id) || (scope == "同级" && parent == n.parent) else { continue }
            nodes[i].wire = n.id == id ? f : (n.wire ?? defaultWire(n,preset,layout)).styled(like:f)
        }
        if scope == "全部",var list = relations {
            for i in list.indices { list[i].format = list[i].format.styled(like:f) }
            relations = list
        }
    }
    mutating func usePreset(_ p:WirePreset) {
        preset = p
        for i in nodes.indices {
            let n = nodes[i]
            var f = p.base(1); f.label = n.wire?.label ?? ""; f.pins = n.wire?.pins ?? [:]
            nodes[i].wire = f.label.isEmpty && !f.manual ? nil : f
            nodes[i].line = nil; nodes[i].path = "曲线"
        }
    }
    mutating func tidyWires() {
        for i in nodes.indices { nodes[i].wire?.pins = [:] }
        if var list = relations {
            for i in list.indices { list[i].format.pins = [:] }
            relations = list
        }
    }
}

private func defaultWire(_ n:MindNodeData,_ preset:WirePreset?,_ layout:MindTree.Layout,_ level:Int = 1) -> WireFormat {
    var f = (preset ?? .classic).base(level)
    if let color = n.line { f.color = color }
    if n.path != "曲线" { f.kind = n.path }
    else if preset == nil {
        if layout == .org { f.kind = "折线" }
        if layout == .fish { f.kind = "直线" }
    }
    return f
}

private extension CGRect { var wireCenter:CGPoint { CGPoint(x:midX,y:midY) } }
private extension CGPoint {
    func plus(_ p:CGPoint) -> CGPoint { CGPoint(x:x+p.x,y:y+p.y) }
    func minus(_ p:CGPoint) -> CGPoint { CGPoint(x:x-p.x,y:y-p.y) }
    func times(_ k:CGFloat) -> CGPoint { CGPoint(x:x*k,y:y*k) }
    func mix(_ p:CGPoint,_ t:CGFloat) -> CGPoint { plus(p.minus(self).times(t)) }
    var length:CGFloat { hypot(x,y) }
    var unit:CGPoint { times(1/max(0.00001,length)) }
    var normal:CGPoint { CGPoint(x:-y,y:x) }
}

struct WireKey {
    let id:UUID, a:Int, b:Int
    var relation:Bool = false
}

extension MindScene {
    var wireKeys:[WireKey] {
        var keys = nodes.indices.compactMap { i in parents[i].map { WireKey(id:nodes[i].id,a:$0,b:i) } }
        if !relations.isEmpty {
            let lookup = Dictionary(uniqueKeysWithValues:nodes.indices.map { (nodes[$0].id,$0) })
            for r in relations {
                if let a = lookup[r.from],let b = lookup[r.to] { keys.append(WireKey(id:r.id,a:a,b:b,relation:true)) }
            }
        }
        return keys
    }
    func routedWires() -> [WireArt] {
        var result = [WireArt]()
        let grid = boxes.count > 96 ? WireGrid(boxes) : nil
        for key in wireKeys {
            result.append(WireArt(self,key,previous:result,grid:grid))
        }
        return result
    }
}

struct WireArt {
    let key:WireKey
    var format:WireFormat
    let weight:CGFloat
    let ink:String
    var points:[CGPoint] = []
    var controls:[String:CGPoint] = [:]
    var anchors:[String:CGPoint] = [:]
    var path = CGMutablePath()
    var ornaments = CGMutablePath()
    var caption = CGRect.zero
    var vertical:Bool
    var detour = false
    var tapered:Bool { format.kind == "渐细分支" && format.dash == "实线" }
    var pattern:[CGFloat] {
        if format.dash == "长虚线" { return [weight*2+12,weight+5] }
        if format.dash == "点划线" { return [weight+8,weight+3,0.1,weight+3] }
        if format.dash == "双点划线" { return [weight+8,weight+3,0.1,weight+3,0.1,weight+3] }
        if format.dash == "点线" { return [0.1,weight+3] }
        if format.dash == "虚线" { return [weight+5,weight+4] }
        return []
    }
    var color:NSColor { Palette.color(ink).withAlphaComponent(min(1,max(0,format.alpha))) }
    init(_ scene:MindScene,_ k:WireKey,override:WireFormat? = nil,previous:[WireArt]? = nil,grid:WireGrid? = nil) {
        key = k
        let node = scene.nodes[k.b],depth = scene.levels[k.b]
        let relation = k.relation ? scene.relations.first(where:{$0.id == k.id}) : nil
        let f = override ?? relation?.format ?? node.wire ?? defaultWire(node,scene.preset,scene.layout,depth)
        format = f; weight = f.weight(depth)
        ink = f.color ?? scene.tint(k.b)
        let a = scene.boxes[k.a],b = scene.boxes[k.b]
        let u = a.wireCenter,v = b.wireCenter
        vertical = scene.layout == .down || scene.layout == .org
        if k.relation || abs(v.x-u.x) < (a.width+b.width)/2 || abs(v.y-u.y) < (a.height+b.height)/2 {
            vertical = abs(v.y-u.y)-(a.height+b.height)/2 > abs(v.x-u.x)-(a.width+b.width)/2
        }
        let sign:CGFloat = vertical ? (v.y >= u.y ? 1 : -1) : (v.x >= u.x ? 1 : -1)
        func port(_ r:CGRect,_ pin:CGPoint?,_ side:CGFloat,_ vert:Bool) -> CGPoint {
            let d = pin ?? (vert ? CGPoint(x:0,y:side) : CGPoint(x:side,y:0))
            let mag = max(0.0001,abs(d.x),abs(d.y))
            return r.wireCenter.plus(CGPoint(x:d.x/mag*r.width/2,y:d.y/mag*r.height/2))
        }
        var s = port(a,f.pins["s"],sign,vertical)
        let t = port(b,f.pins["t"],-sign,vertical)
        if scene.layout == .fish && k.a == 0 && !k.relation && f.pins["s"] == nil {
            s = CGPoint(x:v.x-min(75,b.width*0.6),y:u.y)
        }
        controls = ["s":s,"t":t]
        let diff = t.minus(s),bend = CGFloat(max(0,min(1,f.curve)))
        let offset = vertical ? CGPoint(x:0,y:diff.y*bend) : CGPoint(x:diff.x*bend,y:0)
        let bow = (f.kind == "贝塞尔" || k.relation) ? diff.normal.unit.times(min(65,diff.length*0.24)*bend*2) : .zero
        var c0 = s.plus(offset).plus(bow), d0 = t.minus(offset).plus(bow)
        if ["弧线","反向弧线","S 形曲线"].contains(f.kind) {
            let amplitude = min(96,diff.length*0.65)*bend
            let normal = diff.normal.unit.times(f.kind == "反向弧线" ? -amplitude : amplitude)
            c0 = s.mix(t,1.0/3).plus(normal)
            d0 = s.mix(t,2.0/3).plus(f.kind == "S 形曲线" ? normal.times(-1) : normal)
        }
        let c = c0.plus(f.pins["c"] ?? .zero),d = d0.plus(f.pins["d"] ?? .zero)
        let mid = s.mix(t,0.5)
        anchors = ["c":c0,"d":d0,"m":mid]
        if f.elbow {
            let m = mid.plus(f.pins["m"] ?? .zero)
            let x = vertical ? CGPoint(x:s.x,y:m.y) : CGPoint(x:m.x,y:s.y)
            let y = vertical ? CGPoint(x:t.x,y:m.y) : CGPoint(x:m.x,y:t.y)
            controls["m"] = x.mix(y,0.5)
            points = [s,x,y,t]
        } else if f.kind == "斜折线" {
            let base = mid.plus(diff.normal.unit.times(min(72,diff.length*0.45)*bend))
            let tip = base.plus(f.pins["m"] ?? .zero)
            anchors["m"] = base; controls["m"] = tip
            points = [s,tip,t]
        } else if f.kind == "直线" {
            points = [s,t]
        } else {
            controls["c"] = c; controls["d"] = d
            for i in 0...16 {
                let z = CGFloat(i)/16
                let l = s.mix(c,z),m = c.mix(d,z),r = d.mix(t,z)
                points.append(l.mix(m,z).mix(m.mix(r,z),z))
            }
        }
        if let previous,!f.manual {
            route(scene,previous,grid)
        }
        path.move(to:points[0])
        if !detour && !f.elbow && f.kind != "直线" && f.kind != "斜折线" { path.addCurve(to:t,control1:c,control2:d) }
        else {
            let radius = f.kind == "圆角折线" ? min(40,max(0,f.radius)) : (detour && !f.elbow ? 7.0 : 0)
            for j in points.indices.dropFirst().dropLast() {
                let p = points[j],q = points[j+1]
                let r = min(radius,p.minus(points[j-1]).length/2,q.minus(p).length/2)
                if r > 0 { path.addArc(tangent1End:p,tangent2End:q,radius:r) }
                else { path.addLine(to:p) }
            }
            path.addLine(to:t)
        }
        decorate()
        if !f.label.isEmpty { labelBounds(scene,previous ?? []) }
    }

    mutating func route(_ scene:MindScene,_ earlier:[WireArt],_ grid:WireGrid?) {
        let a = points[0],b = points.last!
        let area = pathBounds(points).insetBy(dx:-5,dy:-5)
        let candidates = (grid?.near(area) ?? Array(scene.boxes.indices)).filter { $0 != key.a && $0 != key.b && area.intersects(scene.boxes[$0]) }
        let peers = earlier.suffix(48).filter { $0.key.a != key.a && $0.key.b != key.a && $0.key.b != key.b && $0.key.a != key.b && $0.path.boundingBoxOfPath.insetBy(dx:-1,dy:-1).intersects(area) }
        let blockers = candidates.filter { cuts(points,scene.boxes[$0].insetBy(dx:-3,dy:-3)) }
        let crosses = peers.contains { crossesWire(points,$0.points) }
        guard !blockers.isEmpty || crosses else { return }
        let obstacle = blockers.reduce(area) { $0.union(scene.boxes[$1]) }
        let region = obstacle.insetBy(dx:-24,dy:-24)
        let nearby = (grid?.near(region) ?? Array(scene.boxes.indices)).filter { $0 != key.a && $0 != key.b && region.intersects(scene.boxes[$0]) }
        let check = earlier.suffix(48).filter { $0.key.a != key.a && $0.key.b != key.a && $0.key.b != key.b && $0.key.a != key.b && $0.path.boundingBoxOfPath.insetBy(dx:-1,dy:-1).intersects(region) }
        func score(_ p:[CGPoint]) -> CGFloat {
            var cost:CGFloat = 0
            for j in nearby where cuts(p,scene.boxes[j].insetBy(dx:-3,dy:-3)) { cost += 4000 }
            for edge in check where crossesWire(p,edge.points) { cost += 160 }
            for j in p.indices.dropFirst() { cost += p[j].minus(p[j-1]).length }
            return cost
        }
        var best = score(points)
        for extra:CGFloat in [9,18] {
            for side:CGFloat in [-1,1] {
                let lead = min(8,(vertical ? abs(a.y-b.y) : abs(a.x-b.x))/4)
                let dir = vertical ? CGPoint(x:0,y:b.y >= a.y ? lead : -lead) : CGPoint(x:b.x >= a.x ? lead : -lead,y:0)
                let left = a.plus(dir), right = b.minus(dir)
                let x = min(956,max(4,side < 0 ? obstacle.minX-extra : obstacle.maxX+extra))
                let y = min(536,max(4,side < 0 ? obstacle.minY-extra : obstacle.maxY+extra))
                let first = vertical ? CGPoint(x:x,y:left.y) : CGPoint(x:left.x,y:y)
                let last = vertical ? CGPoint(x:x,y:right.y) : CGPoint(x:right.x,y:y)
                let option = [a,left,first,last,right,b]
                let cost = score(option)
                if cost < best { best = cost; points = option; detour = true }
            }
        }
    }
    mutating func decorate() {
        if tapered {
            var l = [CGPoint](),r = [CGPoint]()
            for i in points.indices {
                let dir = points[min(i+1,points.count-1)].minus(points[max(0,i-1)]).unit
                let scale = 0.86-0.68*CGFloat(i)/CGFloat(points.count-1)
                let v = dir.normal.times(weight*scale)
                l.append(points[i].plus(v)); r.append(points[i].minus(v))
            }
            ornaments.addLines(between:l+Array(r.reversed())); ornaments.closeSubpath()
        }
        for start in [true,false] {
            let type = start ? format.start : format.end
            let seq = start ? points : Array(points.reversed())
            let p = seq[0]
            guard type != "无",let q = seq.first(where:{$0.minus(p).length > 0.01}) else { continue }
            let dir = q.minus(p).unit
            let size = min(max(6,weight*2.6),max(3,seq.last!.minus(p).length*0.38))
            if type == "菱形" || type == "方块" {
                let half = dir.times(size*0.5),v = half.normal,center = p.plus(half)
                let corners = type == "菱形" ? [p,center.plus(v),center.plus(half),center.minus(v)] :
                    [p.plus(v),center.plus(half).plus(v),center.plus(half).minus(v),p.minus(v)]
                ornaments.addLines(between:corners); ornaments.closeSubpath()
            } else if type == "圆点" {
                let radius = size*0.42, center = p.plus(dir.times(radius))
                ornaments.addEllipse(in:CGRect(x:center.x-radius,y:center.y-radius,width:2*radius,height:2*radius))
            } else {
                let base = p.plus(dir.times(size)),v = dir.normal.times(size*0.48)
                ornaments.move(to:p); ornaments.addLine(to:base.plus(v)); ornaments.addLine(to:base.minus(v)); ornaments.closeSubpath()
            }
        }
    }
    var text:NSAttributedString {
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineBreakMode = .byCharWrapping
        return NSAttributedString(string:format.label,attributes:[.font:NSFont.systemFont(ofSize:13,weight:.medium),.foregroundColor:Palette.color(ink),.paragraphStyle:p])
    }
    mutating func labelBounds(_ scene:MindScene,_ previous:[WireArt]) {
        let size = text.boundingRect(with:CGSize(width:176,height:480),options:[.usesLineFragmentOrigin,.usesFontLeading]).size
        let w = min(188,ceil(size.width)+12),h = min(500,ceil(size.height)+8)
        let total = zip(points,points.dropFirst()).reduce(CGFloat(0)) { $0+$1.0.minus($1.1).length }
        var best = Int.max
        for fraction:CGFloat in [0.5,0.35,0.65,0.2,0.8] {
            var left = total*fraction
            var center = points[0]
            for (a,b) in zip(points,points.dropFirst()) {
                let len = b.minus(a).length
                if left <= len { center = a.mix(b,left/max(0.0001,len)); break }
                left -= len
            }
            for dy:CGFloat in [0,h,-h] {
                let rect = CGRect(x:max(0,min(960-w,center.x-w/2)),y:max(0,min(540-h,center.y-h/2+dy)),width:w,height:h)
                var score = scene.boxes.filter { $0.intersects(rect) }.count
                score += previous.filter { !$0.caption.isEmpty && $0.caption.intersects(rect) }.count
                if score < best { best = score; caption = rect }
                if best == 0 { return }
            }
        }
    }
    func moved(_ handle:String,to p:CGPoint,scene:MindScene) -> WireFormat {
        var f = format
        if handle == "s" || handle == "t" {
            let r = scene.boxes[handle == "s" ? key.a : key.b]
            var delta = CGPoint(x:(p.x-r.midX)/max(0.001,r.width/2),y:(p.y-r.midY)/max(0.001,r.height/2))
            if abs(delta.x) > abs(delta.y) { delta.x = delta.x < 0 ? -1 : 1; delta.y = max(-0.85,min(0.85,delta.y)) }
            else { delta.y = delta.y < 0 ? -1 : 1; delta.x = max(-0.85,min(0.85,delta.x)) }
            f.pins[handle] = delta
        } else if let base = anchors[handle] { f.pins[handle] = p.minus(base) }
        return f
    }
    func hit(_ p:CGPoint,pad:CGFloat) -> Bool {
        if caption.contains(p) || ornaments.contains(p) { return true }
        let width = weight+2*pad
        guard path.boundingBoxOfPath.insetBy(dx:-width,dy:-width).contains(p) else { return false }
        return path.copy(strokingWithWidth:width,lineCap:.round,lineJoin:.round,miterLimit:2).contains(p)
    }
    func draw(_ cg:CGContext) {
        cg.saveGState(); defer { cg.restoreGState() }
        cg.setFillColor(color.cgColor); cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(weight); cg.setLineCap(.round); cg.setLineJoin(.round)
        cg.setLineDash(phase:0,lengths:pattern)
        if !tapered { cg.addPath(path); cg.strokePath() }
        cg.addPath(ornaments); cg.fillPath()
        if !caption.isEmpty {
            cg.setFillColor(NSColor.white.cgColor); cg.fill(caption)
            text.draw(with:caption.insetBy(dx:5,dy:3),options:[.usesLineFragmentOrigin,.usesFontLeading])
        }
    }
    func configure(_ layer:CAShapeLayer) {
        layer.path = path; layer.lineCap = .round; layer.lineJoin = .round
        layer.lineWidth = weight; layer.strokeColor = tapered ? nil : color.cgColor
        layer.lineDashPattern = pattern.isEmpty ? nil : pattern.map { NSNumber(value:Double($0)) }
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        if !ornaments.isEmpty {
            let mark = CAShapeLayer(); mark.path = ornaments; mark.fillColor = color.cgColor
            mark.frame = layer.bounds; layer.addSublayer(mark)
        }
        if !caption.isEmpty {
            let label = CATextLayer(); label.frame = caption; label.string = text
            label.contentsScale = 3; label.backgroundColor = NSColor.white.cgColor; label.isWrapped = true
            label.alignmentMode = .center; layer.addSublayer(label)
        }
    }
}

private func pathBounds(_ p:[CGPoint]) -> CGRect {
    p.reduce(CGRect.null) { $0.union(CGRect(origin:$1,size:CGSize(width:0.01,height:0.01))) }
}
private func cuts(_ p:[CGPoint],_ box:CGRect) -> Bool {
    for (a,b) in zip(p,p.dropFirst()) {
        var lo:CGFloat = 0,hi:CGFloat = 1
        for (pos,delta,mn,mx) in [(a.x,b.x-a.x,box.minX,box.maxX),(a.y,b.y-a.y,box.minY,box.maxY)] {
            if abs(delta)<0.00001 { if pos < mn || pos > mx { hi = -1; break } }
            else { let t = (mn-pos)/delta,u = (mx-pos)/delta; lo = max(lo,min(t,u)); hi = min(hi,max(t,u)) }
        }
        if lo <= hi { return true }
    }
    return false
}
private func crossesWire(_ p:[CGPoint],_ q:[CGPoint]) -> Bool {
    func side(_ a:CGPoint,_ b:CGPoint,_ c:CGPoint) -> CGFloat {
        let d = b.minus(a),e = c.minus(a); return d.x*e.y-d.y*e.x
    }
    for (a,b) in zip(p,p.dropFirst()) {
        for (c,d) in zip(q,q.dropFirst()) {
            if side(a,b,c)*side(a,b,d) < 0 && side(c,d,a)*side(c,d,b) < 0 { return true }
        }
    }
    return false
}

struct WireGrid {
    private var cells = Array(repeating:[Int](),count:24*14)
    init(_ boxes:[CGRect]) {
        for (i,r) in boxes.enumerated() {
            for y in Self.rows(r) {
                for x in Self.cols(r) { cells[y*24+x].append(i) }
            }
        }
    }
    private static func cols(_ r:CGRect) -> ClosedRange<Int> {
        Int(max(0,min(23,r.minX/40)))...Int(max(0,min(23,r.maxX/40)))
    }
    private static func rows(_ r:CGRect) -> ClosedRange<Int> {
        Int(max(0,min(13,r.minY/40)))...Int(max(0,min(13,r.maxY/40)))
    }
    func near(_ r:CGRect) -> [Int] {
        var found = Set<Int>()
        for y in Self.rows(r) {
            for x in Self.cols(r) { found.formUnion(cells[y*24+x]) }
        }
        return Array(found)
    }
}
