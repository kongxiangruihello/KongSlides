import SwiftUI
import Foundation

enum LectureCut: String, Codable, CaseIterable {
    case instant = "无", dissolve = "淡入淡出", push = "推入", wipe = "擦除"
    var transition: AnyTransition {
        switch self {
        case .instant: return .identity
        case .dissolve: return .opacity
        case .push: return .asymmetric(insertion:.move(edge:.trailing),removal:.move(edge:.leading))
        case .wipe: return .asymmetric(insertion:.modifier(active:SlideWipe(amount:0),identity:SlideWipe(amount:1)),removal:.identity)
        }
    }
}

private struct SlideWipe: AnimatableModifier {
    var amount: Double
    var animatableData: Double { get { amount } set { amount = newValue } }
    func body(content:Content) -> some View {
        content.mask(alignment:.leading) { GeometryReader { g in Rectangle().frame(width:max(0,g.size.width*amount)) } }
    }
}

struct LectureEffect: Codable, Equatable {
    enum Kind:String,Codable,CaseIterable {
        case appear = "出现", vanish = "消失", fade = "淡入", fadeOut = "淡出", move = "移入", paragraph = "逐段显示"
        var exit:Bool { self == .vanish || self == .fadeOut }
    }
    enum Trigger:String,Codable,CaseIterable {
        case click = "单击", together = "与上一项同时", after = "上一项之后"
    }
    var kind = Kind.fade
    var trigger = Trigger.click
    var order = 0
    var duration = 0.45
    var delay = 0.0
    var valid:Bool { (0...100000).contains(order) && (0...30).contains(duration) && (0...120).contains(delay) }
}

struct LecturePlan {
    struct Cue {
        var id:UUID
        var effect:LectureEffect
        var group:Int
        var start:Double
        var part:Int
    }
    var cues:[Cue] = []
    var count = 0
    init(_ page:Slide) {
        let sorted = page.objects.enumerated().filter { $0.element.buildEffect != nil && $0.element.teacherOnly != true && $0.element.movie == nil }.sorted {
            let a = $0.element.buildEffect?.order ?? 0, b = $1.element.buildEffect?.order ?? 0
            return a == b ? $0.offset < $1.offset : a < b
        }
        var start = 0.0, end = 0.0
        for pair in sorted {
            let o = pair.element
            guard let effect = o.buildEffect, effect.valid else { continue }
            let parts = effect.kind == .paragraph ? o.text.components(separatedBy:"\n").count : 1
            for part in 0..<parts {
                if effect.trigger == .click || part > 0 { count += 1; start = 0; end = 0 }
                if effect.trigger == .after { start = end }
                start += effect.delay
                cues.append(Cue(id:o.id,effect:effect,group:count,start:start,part:part))
                end = start + effect.duration
            }
        }
    }
    func duration(_ step:Int) -> Double {
        cues.filter { $0.group == step }.map { $0.start + $0.effect.duration }.max() ?? 0
    }
    func frame(_ source:Slide, step:Int, elapsed:Double) -> (Slide,[UUID:Double]) {
        var slide = source
        var alpha = [UUID:Double]()
        var lookup = [UUID:Cue]()
        for cue in cues where lookup[cue.id] == nil || cue.group <= step { lookup[cue.id] = cue }
        slide.objects = source.objects.compactMap { original -> SlideObject? in
            guard original.teacherOnly != true else { return nil }
            guard let cue = lookup[original.id] else { return original }
            var o = original
            let t = cue.group < step ? Double.infinity : (cue.group > step ? -Double.infinity : elapsed-cue.start)
            let p = min(1,max(0,t/max(0.001,cue.effect.duration)))
            switch cue.effect.kind {
            case .paragraph:
                let n = cue.part + (t >= 0 ? 1 : 0)
                guard n > 0 else { return nil }
                let lines = o.text.components(separatedBy:"\n")
                if n < lines.count { o.replaceText(with:lines.prefix(n).joined(separator:"\n")) }
            case .appear: if t < 0 { return nil }
            case .vanish: if t >= 0 { return nil }
            case .fade,.fadeOut,.move:
                let opacity = cue.effect.kind.exit ? 1-p : p
                if opacity == 0 { return nil }
                if opacity < 1 { alpha[o.id] = opacity }
                if cue.effect.kind == .move { o.x -= (1-p)*70 }
            }
            return o
        }
        return (slide,alpha)
    }
}

struct LectureFrame:View {
    let page:Slide
    let images:[UUID:Data]
    let canvas:SlideCanvas
    let cache:SlideImageCache?
    let step:Int
    let since:Date
    var show:PresentationController? = nil
    var projecting = false
    var body:some View {
        let plan = LecturePlan(page)
        let duration = plan.duration(step)
        TimelineView(.animation(minimumInterval:1.0/30,paused:duration == 0 || finished)) { time in
            let elapsed = time.date.timeIntervalSince(since)
            let result = plan.frame(page,step:step,elapsed:elapsed)
            let scenes = show?.mindShows.mapValues { $0.scene } ?? [:]
            SlideSurface(slide:result.0,images:images,canvas:canvas,imageCache:cache,motion:result.1,minds:scenes)
                .overlay {
                    if let show, !show.drawingEnabled, show.pointerMode == 0, !show.projectionBlanked {
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle()).onTapGesture(coordinateSpace:.local) { p in
                                let x = p.x*canvas.width/max(1,geo.size.width)
                                let y = p.y*canvas.height/max(1,geo.size.height)
                                for object in result.0.objects.reversed() {
                                    guard let scene = scenes[object.id] else { continue }
                                    let location = ChartCoordinates(object).source(CGPoint(x:x-object.x,y:y-object.y))
                                    if let i = scene.boxes.lastIndex(where:{$0.contains(location)}) {
                                        show.mindShows[object.id]?.choose(scene.nodes[i].id)
                                        return
                                    }
                                }
                                if projecting { show.step(1) }
                            }
                        }
                    }
                }
                .onChange(of:elapsed >= duration) { _,done in if done { finished = true } }
        }
        .onChange(of:since) { _,_ in finished = false }
    }
    @State private var finished = false
}

struct LectureStudio:View {
    @Environment(\.dismiss) private var dismiss
    @State var page:Slide
    let images:[UUID:Data]
    let canvas:SlideCanvas
    @State var selected:UUID?
    let save:(Slide,Bool)->Void
    @State private var applyAll = false
    @State private var step = 0
    @State private var since = Date()
    @State private var identity = UUID()
    var objects:[SlideObject] { page.objects.filter { $0.movie == nil && $0.teacherOnly != true && $0.decorationSource == nil } }
    var ordered:[SlideObject] { objects.filter { $0.buildEffect != nil }.sorted { ($0.buildEffect?.order ?? 0) < ($1.buildEffect?.order ?? 0) } }
    func bind<T>(_ i:Int,_ key:WritableKeyPath<LectureEffect,T>) -> Binding<T> {
        Binding(get:{ (page.objects[i].buildEffect ?? LectureEffect())[keyPath:key] },set:{ v in
            page.objects[i].buildEffect?[keyPath:key] = v
            step = 0; since = Date()
        })
    }
    func move(_ direction:Int) {
        var list = ordered
        guard let i = list.firstIndex(where:{$0.id == selected}), list.indices.contains(i+direction) else { return }
        list.swapAt(i,i+direction)
        for (order,o) in list.enumerated() {
            if let j = page.objects.firstIndex(where:{$0.id == o.id}) { page.objects[j].buildEffect?.order = order }
        }
        step = 0; since = Date()
    }
    var body:some View {
        let count = LecturePlan(page).count
        VStack(alignment:.leading,spacing:14) {
            Text("动画与转场").font(.title2.bold())
            HStack(alignment:.top,spacing:18) {
                VStack {
                    ZStack {
                        LectureFrame(page:page,images:images,canvas:canvas,cache:nil,step:step,since:since)
                            .id(identity).transition((page.cut ?? .instant).transition)
                    }.frame(width:410,height:245).clipped()
                    HStack {
                        Button("重播转场") { step = 0; since = Date(); withAnimation(.easeInOut(duration:0.4)) { identity = UUID() } }
                        Button("上一步") { step -= 1; since = .distantPast }.disabled(step == 0)
                        Text("\(step) / \(count)").monospacedDigit()
                        Button("下一步") { step += 1; since = Date() }.disabled(step >= count)
                    }
                    Picker("切换效果",selection:Binding(get:{page.cut ?? .instant},set:{page.cut = $0})) {
                        ForEach(LectureCut.allCases,id:\.self) { Text($0.rawValue) }
                    }
                    Toggle("将转场应用到全部页面",isOn:$applyAll)
                }
                VStack(alignment:.leading,spacing:10) {
                    Picker("对象",selection:$selected) {
                        Text("选择对象").tag(nil as UUID?)
                        ForEach(objects) { o in Text(o.label).tag(Optional(o.id)) }
                    }
                    if let i = page.objects.firstIndex(where:{$0.id == selected}),objects.contains(where:{$0.id == selected}) {
                        if page.objects[i].buildEffect == nil {
                            Button("添加动画") {
                                page.objects[i].buildEffect = LectureEffect(order:(ordered.last?.buildEffect?.order ?? -1)+1)
                                step = 0; since = Date()
                            }
                        } else {
                            Picker("效果",selection:bind(i,\.kind)) {
                                ForEach(LectureEffect.Kind.allCases.filter { $0 != .paragraph || page.objects[i].kind == .text },id:\.self) { Text($0.rawValue) }
                            }
                            Picker("开始",selection:bind(i,\.trigger)) {
                                ForEach(LectureEffect.Trigger.allCases,id:\.self) { Text($0.rawValue) }
                            }
                            Stepper("持续 \(bind(i,\.duration).wrappedValue,specifier:"%.2f") 秒",value:bind(i,\.duration),in:0.05...10,step:0.05)
                            Stepper("延迟 \(bind(i,\.delay).wrappedValue,specifier:"%.1f") 秒",value:bind(i,\.delay),in:0...30,step:0.1)
                            HStack {
                                Button("上移") { move(-1) }
                                Button("下移") { move(1) }
                                Button("移除") { page.objects[i].buildEffect = nil; step = 0; since = Date() }
                            }
                        }
                    }
                    List(selection:$selected) {
                        ForEach(Array(ordered.enumerated()),id:\.element.id) { i,o in
                            Text("\(i+1)  \(o.buildEffect?.kind.rawValue ?? "") · \(o.label)").lineLimit(1).tag(o.id)
                        }
                    }.frame(minHeight:120)
                }.frame(width:320)
            }
            Divider()
            HStack {
                Text("放映时按空格或右方向键推进，左方向键回退。").font(.caption)
                Spacer()
                Button("取消") { dismiss() }
                Button("完成") { save(page,applyAll); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:800,height:510)
        .onAppear { if !objects.contains(where:{$0.id == selected}) { selected = objects.first?.id } }
    }
}
