import AppKit
import Foundation

struct ClipOptions: Codable, Equatable {
    var start = 0.0
    var end = 0.0
    var automatic = false
    var loop = false
    var valid: Bool { (0...864000).contains(start) && (end == 0 || (end > start && end <= 864000)) }
    func limit(_ duration: Double) -> Double { end > 0 ? min(end,duration) : duration }
}

struct StudioAsset {
    var png: Data
    var pdf: Data?
    static func make(size: CGSize, draw: (CGContext,CGRect)->Void) throws -> Self {
        let data = NSMutableData()
        var box = CGRect(origin:.zero,size:size)
        guard let consumer = CGDataConsumer(data:data), let cg = CGContext(consumer:consumer,mediaBox:&box,nil) else { throw CocoaError(.fileWriteUnknown) }
        cg.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:cg,flipped:false)
        draw(cg,box)
        NSGraphicsContext.restoreGraphicsState()
        cg.endPDFPage()
        cg.closePDF()
        guard let provider = CGDataProvider(data:data as CFData), let pdf = CGPDFDocument(provider), let page = pdf.page(at:1) else { throw CocoaError(.fileReadCorruptFile) }
        let scale = min(4,2400/max(size.width,size.height))
        guard let bitmap = CGContext(data:nil,width:max(1,Int(size.width*scale)),height:max(1,Int(size.height*scale)),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.scaleBy(x:scale,y:scale)
        bitmap.drawPDFPage(page)
        guard let image = bitmap.makeImage(), let png = PhotoStorage.png(image) else { throw CocoaError(.fileWriteUnknown) }
        return Self(png:png,pdf:data as Data)
    }
    static func read(_ url:URL) throws -> Self {
        if url.pathExtension.lowercased() == "svg" {
            guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max) <= 8_388_608 else { throw CocoaError(.fileReadTooLarge) }
            let bytes = try Data(contentsOf:url)
            guard let xml = String(data:bytes,encoding:.utf8)?.lowercased(), xml.contains("<svg"),
                  !["<!doctype","<!entity","<script","<foreignobject","<image","@import","href="].contains(where:xml.contains),
                  let image = NSImage(data:bytes), image.size.width > 0, image.size.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let scale = 1200 / max(image.size.width,image.size.height)
            return try make(size:CGSize(width:image.size.width*scale,height:image.size.height*scale)) { _,rect in
                image.draw(in:rect)
            }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil), let image = PhotoStorage.thumbnail(source), let png = PhotoStorage.png(image) else { throw CocoaError(.fileReadCorruptFile) }
        return Self(png:png)
    }
}

struct CourseGraphic: Codable, Equatable {
    enum Kind: String, CaseIterable, Codable {
        case bar = "柱状图", line = "折线图", pie = "饼图", timeline = "历史时间轴", lineage = "师承谱系", tree = "层级图", flow = "流程图", mindMap = "思维导图"
        var sample: String {
            switch self {
            case .timeline: return "1840,鸦片战争\n1895,公车上书\n1911,辛亥革命\n1919,五四运动"
            case .lineage: return "孔子\n曾参,孔子\n子夏,孔子\n子贡,孔子"
            case .mindMap: return "孔子思想\n修己,孔子思想\n待人,孔子思想\n为政,孔子思想\n教育,孔子思想\n克己复礼,修己\n见贤思齐,修己\n忠恕,待人\n为政以德,为政\n有教无类,教育\n因材施教,教育"
            case .tree: return "课程\n导论,课程\n专题,课程\n原典,专题\n诠释,专题"
            case .flow: return "提出问题\n考辨史料\n比较观点\n形成解释"
            default: return "甲,32\n乙,46\n丙,22"
            }
        }
        var hint: String {
            switch self {
            case .timeline: return "每行写 年份,事件。公元前用负数，按年份排序。"
            case .mindMap: return "首行写中心主题，其余每行写「分支，所属主题」。可重名，优先关联上方最近的同名主题。"
            case .tree,.lineage: return "第一行是根节点，其余每行写 名称,上级名称。上级须先出现。"
            case .flow: return "每行一个步骤，按输入顺序连接。"
            default: return "每行写 名称,数值，可从表格粘贴两列。"
            }
        }
    }
    var kind = Kind.bar
    var title = "示例数据"
    var source = Kind.bar.sample
    var mind: MindTree?
    struct Issue: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    struct Row { var label:String; var value: Double = 0; var parent:Int?; var level = 0 }
    private func mindRows() throws -> [Row] {
        var rows = [Row]()
        var parents = [String]()
        var numbers = [Int]()
        var firstIndex = [String:Int]()
        let separators = CharacterSet(charactersIn:",，\t")
        for (offset,line) in source.split(omittingEmptySubsequences:false,whereSeparator:\.isNewline).enumerated() {
            let text = String(line).trimmingCharacters(in:.whitespacesAndNewlines)
            if text.isEmpty { continue }
            var parts = text.components(separatedBy:separators).map { $0.trimmingCharacters(in:.whitespaces) }
            while parts.last == "" { parts.removeLast() }
            guard let name = parts.first, !name.isEmpty, parts.count <= 2,
                  !rows.isEmpty || parts.count == 1 else {
                throw Issue(message:"第 \(offset+1) 行格式有误。首行只写中心主题，其余行写「分支，所属主题」。")
            }
            if firstIndex[name] == nil { firstIndex[name] = rows.count }
            parents.append(parts.count == 2 ? parts[1] : "")
            numbers.append(offset+1)
            rows.append(Row(label:name))
        }
        guard !rows.isEmpty else { throw Issue(message:"请输入中心主题。") }
        var previous = [rows[0].label:0]
        var children = Array(repeating:[Int](),count:rows.count)
        for i in rows.indices.dropFirst() {
            let name = parents[i]
            guard let parent = (name.isEmpty ? Optional(0) : (previous[name] ?? firstIndex[name])) else {
                throw Issue(message:"第 \(numbers[i]) 行找不到所属主题「\(name)」。")
            }
            rows[i].parent = parent
            children[parent].append(i)
            previous[rows[i].label] = i
        }
        var queue = [0]
        var cursor = 0
        while cursor < queue.count {
            let i = queue[cursor]
            cursor += 1
            let level = rows[i].level+1
            for j in children[i] {
                rows[j].level = level
                queue.append(j)
            }
        }
        if let i = rows.indices.dropFirst().first(where:{ rows[$0].level == 0 }) {
            throw Issue(message:"第 \(numbers[i]) 行的上级关系存在循环，请检查「\(rows[i].label)」的所属主题。")
        }
        return rows
    }

    func rows() throws -> [Row] {
        if kind == .mindMap { return try mindRows() }
        let lines = source.split(whereSeparator:\.isNewline)
        guard (1...12).contains(lines.count), title.count <= 30 else { throw Issue(message:"请输入 1 至 12 行，标题不超过 30 个字。") }
        var result:[Row] = []
        for (i,line) in lines.enumerated() {
            let f = line.components(separatedBy:CharacterSet(charactersIn:",，\t")).map { $0.trimmingCharacters(in:.whitespaces) }
            let issue = Issue(message:"请检查第 \(i+1) 行。"+kind.hint)
            guard let first = f.first, !first.isEmpty else { throw issue }
            var row = Row(label:first)
            switch kind {
            case .tree,.lineage,.mindMap:
                if i > 0 {
                    guard f.count == 2, !result.contains(where:{$0.label == first}), let parent = result.firstIndex(where:{$0.label == f[1]}) else { throw issue }
                    row.parent = parent; row.level = result[parent].level+1
                } else if f.count != 1 { throw issue }
            case .timeline:
                guard f.count == 2, let year = Int(first), abs(Double(year)) <= 99999, year != 0, !f[1].isEmpty else { throw issue }
                row.label = f[1]; row.value = Double(year)
            case .flow: guard f.count == 1 else { throw issue }
            default:
                guard f.count == 2, let v = Double(f[1]), abs(v) <= 1e12, kind != .pie || v >= 0 else { throw issue }
                row.value = v
            }
            guard row.label.count <= 16 else { throw Issue(message:"请把第 \(i+1) 行的名称缩短到 16 个字以内。") }
            result.append(row)
        }
        if kind == .pie && result.allSatisfy({$0.value == 0}) { throw Issue(message:"饼图总值需要大于零。") }
        if kind == .timeline { result.sort { $0.value < $1.value } }
        return result
    }
    func asset(hit: ((ChartHit)->Void)? = nil) throws -> StudioAsset {
        if kind == .mindMap, let mind, mind.valid, mind.source == source { return try mind.asset(title:title) }
        let rows = try rows()
        let n = rows.count
        let colors = ["285C64","B05434","678C9F","B89244","576559","85608C","3969AC","934653","429484","A8714B","7E799D","758C42"]
        let ink = "233443"
        func render(_ cg:CGContext,_ box:CGRect) {
            func fill(_ r:CGRect,_ color:String,_ radius:Double = 0) {
                cg.setFillColor(Palette.color(color).cgColor)
                cg.addPath(CGPath(roundedRect:r,cornerWidth:radius,cornerHeight:radius,transform:nil)); cg.fillPath()
            }
            func line(_ a:CGPoint,_ b:CGPoint,_ color:String,_ weight:CGFloat=2) {
                cg.setStrokeColor(Palette.color(color).cgColor); cg.setLineWidth(weight)
                cg.move(to:a); cg.addLine(to:b); cg.strokePath()
            }
            func label(_ s:String,_ x:Double,_ y:Double,_ width:Double,_ size:Double,_ color:String = "233443") {
                let font = NSFont.systemFont(ofSize:size,weight:.medium)
                let text = NSAttributedString(string:s,attributes:[.font:font,.foregroundColor:Palette.color(color)])
                let measured = text.size()
                let factor = min(1,width/max(1,measured.width))
                cg.saveGState(); cg.translateBy(x:x,y:y); cg.scaleBy(x:factor,y:factor)
                text.draw(at:CGPoint(x:-measured.width/2,y:-measured.height/2)); cg.restoreGState()
            }
            fill(box,"FFFFFF")
            hit?(ChartHit(-1,CGRect(x:30,y:459,width:900,height:80)))
            label(title,480,493,880,30)
            line(CGPoint(x:40,y:458),CGPoint(x:920,y:458),"D0D9DB",1)
            let values = rows.map(\.value)
            let step = 864.0 / Double(n)
            switch kind {
            case .bar,.line:
                let minimum = min(0,values.min() ?? 0)
                let maximum = max(0,values.max() ?? 0)
                let span = max(maximum-minimum,0.000000001)
                func height(_ v:Double) -> Double { 91 + (v-minimum)/span*309 }
                let base = height(0)
                line(CGPoint(x:42,y:base),CGPoint(x:918,y:base),ink)
                var prior:CGPoint?
                for (i,row) in rows.enumerated() {
                    let x = 48+(Double(i)+0.5)*step, y = height(row.value)
                    if kind == .bar {
                        let w = min(96,step*0.6)
                        fill(CGRect(x:x-w/2,y:min(y,base),width:w,height:abs(y-base)),colors[0])
                    } else {
                        let pt = CGPoint(x:x,y:y)
                        if let prior { line(prior,pt,colors[0],3) }
                        prior = pt; fill(CGRect(x:x-5,y:y-5,width:10,height:10),colors[1],5)
                    }
                    hit?(ChartHit(i,CGRect(x:x-step/2,y:14,width:step,height:50)))
                    hit?(ChartHit(i,CGRect(x:x-step*0.41,y:(kind == .bar ? min(base,y) : y)-32,width:step*0.82,height:(kind == .bar ? abs(y-base) : 0)+65),number:true))
                    label(row.label,x,38,step-6,19)
                    label(row.value.formatted(),x,y+(row.value<0 ? -17 : 18),step-3,18)
                }
            case .pie:
                let sum = values.reduce(0,+)
                var angle = Double.pi/2
                for (i,row) in rows.enumerated() {
                    let next = angle + row.value/sum*2*Double.pi
                    if next > angle {
                        let middle = (angle+next)/2
                        hit?(ChartHit(i,CGRect(x:285+105*cos(middle)-18,y:240+105*sin(middle)-18,width:36,height:36),number:true,sector:angle...next))
                        cg.move(to:CGPoint(x:285,y:240))
                        cg.addArc(center:CGPoint(x:285,y:240),radius:180,startAngle:angle,endAngle:next,clockwise:false)
                        cg.closePath(); cg.setFillColor(Palette.color(colors[i]).cgColor); cg.fillPath()
                    }
                    angle = next
                    let pitch:Double = min(46.0,380.0/Double(n))
                    let y:Double = 240.0 + (Double(n-1)*0.5-Double(i))*pitch
                    hit?(ChartHit(i,CGRect(x:520,y:y-pitch/2,width:238,height:pitch)))
                    hit?(ChartHit(i,CGRect(x:758,y:y-pitch/2,width:178,height:pitch),number:true))
                    fill(CGRect(x:530,y:y-8,width:16,height:16),colors[i],3)
                    label(row.label,658,y,200,19); label(row.value.formatted(),802,y,78,17)
                    label(String(format:"%.1f%%",row.value/sum*100),884,y,74,17)
                }
            case .timeline:
                line(CGPoint(x:45,y:236),CGPoint(x:915,y:236),colors[0],3)
                for (i,row) in rows.enumerated() {
                    let x = 48+(Double(i)+0.5)*step, sign = i%2 == 0 ? 1.0 : -1.0
                    line(CGPoint(x:x,y:236),CGPoint(x:x,y:236+75*sign),colors[0])
                    fill(CGRect(x:x-6,y:230,width:12,height:12),colors[1],6)
                    hit?(ChartHit(i,CGRect(x:x-step/2,y:236+99*sign-19,width:step,height:38),number:true))
                    hit?(ChartHit(i,CGRect(x:x-step/2,y:218,width:step,height:36),number:true))
                    hit?(ChartHit(i,CGRect(x:x-min(step*0.9,x-5,955-x),y:236+136*sign-18,width:2*min(step*0.9,x-5,955-x),height:36)))
                    let year = Int(row.value)
                    label(year < 0 ? "前\(-year)" : "\(year)",x,236+99*sign,step,24,colors[1])
                    label(row.label,x,236+136*sign,min(step*1.8,2*min(x,960-x)-10),20)
                }
            case .mindMap:
                let layout = Self.mindLayout(rows)
                for i in rows.indices.dropFirst() {
                    guard let parent = rows[i].parent else { continue }
                    let a = layout[parent].box, b = layout[i].box
                    let start = a.midX < b.midX ? a.maxX : a.minX
                    let end = a.midX < b.midX ? b.minX : b.maxX
                    let bend = (start+end)/2
                    cg.setLineWidth(parent == 0 ? 3 : 2)
                    cg.setStrokeColor(Palette.color(colors[layout[i].branch % colors.count]).cgColor)
                    cg.move(to:CGPoint(x:start,y:a.midY))
                    cg.addCurve(to:CGPoint(x:end,y:b.midY),control1:CGPoint(x:bend,y:a.midY),control2:CGPoint(x:bend,y:b.midY))
                    cg.strokePath()
                }
                for i in rows.indices {
                    let node = layout[i], r = node.box
                    hit?(ChartHit(i,r))
                    let color = i == 0 ? ink : colors[node.branch % colors.count]
                    let primary = rows[i].level <= 1
                    let radius = min(10,min(r.width,r.height)*0.35)
                    let border = min(1.5,radius*0.4)
                    let textWidth = r.width-min(10,r.width*0.12)
                    fill(r,color,radius)
                    if !primary { fill(r.insetBy(dx:border,dy:border),"FFFFFF",radius-border) }
                    let name = rows[i].label
                    let font = i == 0 ? 24.0 : (primary ? 20.0 : 18.0)
                    let fg = primary ? "FFFFFF" : ink
                    if Double(name.count)*font > r.width && name.count > 3 {
                        let split = (name.count+1)/2
                        let dy = min(font*0.59,r.height*0.22)
                        label(String(name.prefix(split)),r.midX,r.midY+dy,textWidth,min(font,dy*1.65),fg)
                        label(String(name.dropFirst(split)),r.midX,r.midY-dy,textWidth,min(font,dy*1.65),fg)
                    } else { label(name,r.midX,r.midY,textWidth,min(font,r.height*0.65),fg) }
                }
            case .tree,.lineage,.flow:
                let levels = kind == .flow ? (n+3)/4 : 1+(rows.map(\.level).max() ?? 0)
                let dy = 410.0/Double(levels)
                var centers = Array(repeating:CGPoint.zero,count:n)
                var widths = Array(repeating:0.0,count:n)
                let h = min(58,dy*0.63)
                for level in 0..<levels {
                    let indices = rows.indices.filter { (i:Int) -> Bool in
                        if kind == .flow { return i / 4 == level }
                        return rows[i].level == level
                    }
                    let dx = 890.0 / Double(indices.count)
                    for (k,i) in indices.enumerated() {
                        let j = kind == .flow && level%2 == 1 ? indices.count-1-k : k
                        centers[i] = CGPoint(x:35+(Double(j)+0.5)*dx,y:445-(Double(level)+0.5)*dy)
                        widths[i] = min(250,dx*0.82)
                    }
                }
                for i in rows.indices.dropFirst() {
                    let j = kind == .flow ? i-1 : (rows[i].parent ?? 0)
                    let a = centers[j], b = centers[i]
                    if a.y == b.y {
                        line(a,b,colors[0]); label(a.x < b.x ? "▶" : "◀",(a.x+b.x)/2,b.y,22,20,colors[0])
                    } else {
                        let y = (a.y+b.y)/2
                        line(a,CGPoint(x:a.x,y:y),colors[0]); line(CGPoint(x:a.x,y:y),CGPoint(x:b.x,y:y),colors[0]); line(CGPoint(x:b.x,y:y),b,colors[0])
                        if kind == .flow { label("▼",b.x,Double(b.y)+h/2+13,20,18,colors[0]) }
                    }
                }
                for i in rows.indices {
                    let p = centers[i], w = widths[i]
                    hit?(ChartHit(i,CGRect(x:Double(p.x)-w/2,y:Double(p.y)-h/2,width:w,height:h)))
                    fill(CGRect(x:Double(p.x)-w/2,y:Double(p.y)-h/2,width:w,height:h),i == 0 ? colors[1] : colors[0],7)
                    label(rows[i].label,p.x,p.y,w-12,min(21,h*0.72),"FFFFFF")
                }
            }
        }
        return try StudioAsset.make(size:CGSize(width:960,height:540),draw:render)
    }
}

extension CourseGraphic {
    struct MindNode {
        var box = CGRect.zero
        var branch = 0
    }

    // Allocate vertical lanes by leaf count so siblings never share a lane.
    static func mindLayout(_ rows:[Row]) -> [MindNode] {
        guard !rows.isEmpty else { return [] }
        var nodes = Array(repeating:MindNode(),count:rows.count)
        nodes[0].box = CGRect(x:396,y:194,width:168,height:76)
        var children = Array(repeating:[Int](),count:rows.count)
        for i in rows.indices where i > 0 {
            if let p = rows[i].parent { children[p].append(i) }
        }
        var weight = Array(repeating:1,count:rows.count)
        var depth = rows.map(\.level)
        var order = [0]
        var cursor = 0
        while cursor < order.count {
            let i = order[cursor]
            cursor += 1
            order.append(contentsOf:children[i])
        }
        for i in order.reversed() where !children[i].isEmpty {
            weight[i] = children[i].reduce(0) { $0 + weight[$1] }
            depth[i] = children[i].map { depth[$0] }.max() ?? 0
        }
        var sides = [[Int](),[Int]()]
        var totals = [0,0]
        for i in children[0] {
            let side = totals[0] <= totals[1] ? 0 : 1
            sides[side].append(i)
            totals[side] += weight[i]
        }
        for side in 0...1 where totals[side] > 0 {
            let direction = side == 0 ? 1.0 : -1.0
            let columns = sides[side].map { depth[$0] }.max() ?? 1
            let dx = 372.0 / Double(columns)
            let dy = 410.0 / Double(totals[side])
            let w = min(218,dx*0.81)
            let h = min(58,dy*0.78)
            var stack = [(Int,Int,Int)]()
            var start = 0
            for i in sides[side] {
                stack.append((i,start,i-1))
                start += weight[i]
            }
            while let (i,first,branch) = stack.popLast() {
                let x = 480 + direction*(84 + (Double(rows[i].level)-0.5)*dx)
                let y = 437 - (Double(first)+Double(weight[i])/2)*dy
                nodes[i] = MindNode(box:CGRect(x:x-w/2,y:y-h/2,width:w,height:h),branch:branch)
                var offset = first
                for j in children[i] {
                    stack.append((j,offset,branch))
                    offset += weight[j]
                }
            }
        }
        return nodes
    }
}
