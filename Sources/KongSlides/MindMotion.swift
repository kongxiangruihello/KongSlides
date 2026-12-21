import AppKit
import CoreText

enum MindTheme:String,Codable,CaseIterable {
    case classic = "经典", lake = "湖山", book = "书院", ink = "水墨"
    var colors:[String] {
        switch self {
        case .classic:return ["286365","A64D32","346790","80537C","8D651D","43674A"]
        case .lake:return ["26666E","315982","496F57","496F88","49605F"]
        case .book:return ["8A4133","625331","354F6C","664960","6B513F"]
        case .ink:return ["35404A","525A64","496269","584F4C","434449"]
        }
    }
    var root:String {
        switch self {
        case .classic:return "203749"
        case .lake:return "143F4D"
        case .book:return "562F23"
        case .ink:return "232A31"
        }
    }
}

enum NodeMetrics {
    private static let cache:NSCache<NSString,NSString> = {
        let c = NSCache<NSString,NSString>(); c.countLimit = 2048; c.totalCostLimit = 2_000_000; return c
    }()
    static func wrap(_ text:String,font:NSFont,width:CGFloat) -> String {
        let key = "\(font.fontName)|\(font.pointSize)|\(width)|\(text)" as NSString
        if let v = cache.object(forKey:key) { return v as String }
        var output = [String]()
        for s in text.components(separatedBy:"\n") {
            if s.isEmpty { output.append(""); continue }
            let a = NSAttributedString(string:s,attributes:[.font:font])
            let typesetter = CTTypesetterCreateWithAttributedString(a)
            var start = 0
            while start < a.length {
                let n = CTTypesetterSuggestLineBreak(typesetter,start,Double(width))
                let count = n > 0 ? n : (s as NSString).rangeOfComposedCharacterSequence(at:start).length
                output.append((s as NSString).substring(with:NSRange(location:start,length:count)))
                start += count
            }
        }
        let result = output.joined(separator:"\n")
        cache.setObject(result as NSString,forKey:key,cost:key.length*4)
        return result
    }
    static func size(_ text:String,node:MindNodeData,root:Bool) -> CGSize {
        let size = node.size+(root ? 3 : 0)
        let font = NSFont(name:node.font,size:size) ?? NSFont.systemFont(ofSize:size,weight:node.bold ? .bold : .medium)
        let lines = wrap(text,font:font,width:226).components(separatedBy:"\n")
        let w = lines.map { ($0 as NSString).size(withAttributes:[.font:font]).width }.max() ?? 0
        let extra:CGFloat = (node.picture == nil ? 0 : 42)+(node.symbol.isEmpty ? 0 : 24)
        return CGSize(width:min(320,max(root ? 136 : 92,ceil(w)+34+extra)),height:min(260,max(44,ceil(size*1.32*Double(lines.count))+16)))
    }
}

struct MindIndex {
    let ids:[UUID:Int]
    var children:[[Int]]
    init(_ scene:MindScene) {
        ids = Dictionary(uniqueKeysWithValues:scene.nodes.enumerated().map { ($0.element.id,$0.offset) })
        children = Array(repeating:[],count:scene.nodes.count)
        for (i,p) in scene.parents.enumerated() { if let p { children[p].append(i) } }
    }
    func subtree(_ i:Int) -> [Int] {
        guard children.indices.contains(i) else { return [] }
        var result = [i], k = 0
        while k < result.count { let next = children[result[k]]; result.append(contentsOf:next); k += 1 }
        return result
    }
}

struct BranchDrag {
    var root:Int
    var start:CGPoint
    let moving:[Int]
    let skipped:Set<Int>
    let hull:CGRect
    let originBox:CGRect
    init(_ i:Int,_ p:CGPoint,_ scene:MindScene,_ index:MindIndex,also:Set<UUID> = []) {
        root = i; start = p; originBox = scene.boxes[i]
        var members = Set(index.subtree(i))
        for id in also {
            if let j = index.ids[id],!members.contains(j) { members.formUnion(index.subtree(j)) }
        }
        moving = members.sorted()
        skipped = Set(moving)
        hull = moving.reduce(CGRect.null) { $0.union(scene.boxes[$1]) }
    }
    func target(_ p:CGPoint,_ scene:MindScene) -> Int? {
        scene.boxes.indices.reversed().first { !skipped.contains($0) && scene.boxes[$0].contains(p) }
    }
    func shift(_ p:CGPoint,_ scene:MindScene,tolerance:CGFloat) -> CGPoint {
        let box = originBox
        var x = p.x-start.x,y = p.y-start.y
        var bestX = tolerance, bestY = tolerance, snapX:CGFloat = 0, snapY:CGFloat = 0
        for i in scene.boxes.indices where !skipped.contains(i) {
            let r = scene.boxes[i]
            let dx = r.midX-box.midX-x,dy = r.midY-box.midY-y
            if abs(dx)<bestX { bestX = abs(dx); snapX = dx }
            if abs(dy)<bestY { bestY = abs(dy); snapY = dy }
            let gap:CGFloat = 18
            let edgeX = (box.midX+x < r.midX ? r.minX-gap-box.maxX : r.maxX+gap-box.minX)-x
            let edgeY = (box.midY+y < r.midY ? r.minY-gap-box.maxY : r.maxY+gap-box.minY)-y
            if abs(edgeX)<bestX { bestX = abs(edgeX); snapX = edgeX }
            if abs(edgeY)<bestY { bestY = abs(edgeY); snapY = edgeY }
        }
        x = min(960-hull.maxX,max(-hull.minX,x+snapX))
        y = min(540-hull.maxY,max(-hull.minY,y+snapY))
        return CGPoint(x:x,y:y)
    }
    func commit(_ delta:CGPoint,scene:MindScene,tree:inout MindTree) {
        let positions = Dictionary(uniqueKeysWithValues:moving.map { i in
            (scene.nodes[i].id,CGPoint(x:scene.boxes[i].midX+delta.x,y:scene.boxes[i].midY+delta.y))
        })
        for i in tree.nodes.indices {
            if let p = positions[tree.nodes[i].id] { tree.nodes[i].point = p }
        }
    }
}

extension MindTree {
    mutating func attachBranch(_ id:UUID,to parent:UUID) -> Bool {
        let ids = Set(branch(id).map(\.id))
        guard move(id,to:parent) else { return false }
        for i in nodes.indices where ids.contains(nodes[i].id) { nodes[i].point = nil }
        return true
    }
}
