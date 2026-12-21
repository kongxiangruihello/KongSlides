import SwiftUI
import AppKit

extension SlideObject {
    var canDragCrop:Bool {
        kind == .image && imageID != nil && movie == nil && !isLocked && decorationSource == nil
    }
}

enum CropGrip:Int,CaseIterable {
    case nw,n,ne,w,move,e,sw,s,se
    var x:Int { rawValue % 3 - 1 }
    var y:Int { rawValue / 3 - 1 }
}

// Rectangles are in unrotated source coordinates with a top-left origin.
// All drags start from a snapshot, so rounding never accumulates between events.
struct CanvasCrop {
    let object:SlideObject
    let full:CGRect
    let initial:CGRect
    let limit:CGRect
    let rotation:CGFloat
    let fx:CGFloat
    let fy:CGFloat

    init(_ object:SlideObject) {
        self.object = object
        let crop = object.pictureCrop ?? PictureCrop()
        let width = object.width / (1-crop.left-crop.right)
        let height = object.height / (1-crop.top-crop.bottom)
        full = CGRect(x:0,y:0,width:width,height:height)
        initial = CGRect(x:crop.left*width,y:crop.top*height,width:object.width,height:object.height)
        limit = full.union(initial)
        rotation = object.pictureAppearance?.clockwiseRadians ?? 0
        fx = object.pictureAppearance?.flipHorizontal == true ? -1 : 1
        fy = object.pictureAppearance?.flipVertical == true ? -1 : 1
    }

    func pagePoint(_ p:CGPoint) -> CGPoint {
        let delta = CGPoint(x:(p.x-initial.midX)*fx,y:(p.y-initial.midY)*fy)
            .applying(CGAffineTransform(rotationAngle:rotation))
        return CGPoint(x:object.frame.midX+delta.x,y:object.frame.midY+delta.y)
    }

    var bounds:CGRect {
        let center = pagePoint(CGPoint(x:limit.midX,y:limit.midY))
        let rect = CGRect(x:center.x-limit.width/2,y:center.y-limit.height/2,width:limit.width,height:limit.height)
        return object.pictureAppearance?.bounds(of:rect) ?? rect
    }

    func drag(_ start:CGRect,_ grip:CropGrip,_ translation:CGSize,scale:CGFloat) -> CGRect {
        guard scale > 0 else { return start }
        let delta = CGPoint(x:translation.width/scale,y:translation.height/scale)
            .applying(CGAffineTransform(rotationAngle:-rotation))
        let dx = delta.x*fx, dy = delta.y*fy
        if grip == .move {
            let x = min(limit.maxX-start.width,max(limit.minX,start.minX+dx))
            let y = min(limit.maxY-start.height,max(limit.minY,start.minY+dy))
            return CGRect(origin:CGPoint(x:x,y:y),size:start.size)
        }
        let minW = min(start.width,max(1,full.width*0.01002))
        let minH = min(start.height,max(1,full.height*0.01002))
        var l = start.minX, t = start.minY, r = start.maxX, b = start.maxY
        if grip.x < 0 { l = min(r-minW,max(limit.minX,l+dx)) }
        if grip.x > 0 { r = max(l+minW,min(limit.maxX,r+dx)) }
        if grip.y < 0 { t = min(b-minH,max(limit.minY,t+dy)) }
        if grip.y > 0 { b = max(t+minH,min(limit.maxY,b+dy)) }
        return CGRect(x:l,y:t,width:r-l,height:b-t)
    }

    func result(_ area:CGRect) -> SlideObject? {
        guard object.canDragCrop else { return nil }
        if area == initial { return object }
        let crop = PictureCrop(left:area.minX/full.width,top:area.minY/full.height,
                               right:(full.maxX-area.maxX)/full.width,bottom:(full.maxY-area.maxY)/full.height)
        let center = pagePoint(CGPoint(x:area.midX,y:area.midY))
        var item = object
        item.x = center.x-area.width/2; item.y = center.y-area.height/2
        item.width = area.width; item.height = area.height
        guard crop.isValid,(1...10000).contains(item.width),(1...10000).contains(item.height),
              abs(item.x) <= 10000,abs(item.y) <= 10000 else { return nil }
        item.pictureCrop = crop == PictureCrop() ? nil : crop
        return item
    }
}

struct PictureCropWorkspace:View {
    let crop:CanvasCrop
    let slide:Slide
    let images:[UUID:Data]
    let canvas:SlideCanvas
    let hidden:Set<UUID>
    let cache:SlideImageCache
    let cancel:()->Void
    let apply:(SlideObject)->Void
    @State private var area:CGRect
    @State private var start:CGRect?
    @State private var focus = false
    @State private var zoom = 1.0

    init(object:SlideObject,slide:Slide,images:[UUID:Data],canvas:SlideCanvas,hidden:Set<UUID>,cache:SlideImageCache,
         cancel:@escaping ()->Void,apply:@escaping (SlideObject)->Void) {
        let model = CanvasCrop(object)
        self.crop = model; self.slide = slide; self.images = images
        self.canvas = canvas; self.hidden = hidden; self.cache = cache
        self.cancel = cancel; self.apply = apply
        _area = State(initialValue:model.initial)
    }

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Label("裁剪图片",systemImage:"crop").font(.headline)
                Button(focus ? "查看整页" : "聚焦图片") { focus.toggle(); zoom = 1 }
                Slider(value:$zoom,in:1...5).frame(width:100)
                Button("还原原图") { area = crop.full }
                Button("重置本次调整") { area = crop.initial }
                Spacer()
                Button("取消",action:cancel).keyboardShortcut(.cancelAction)
                Button("应用裁剪") { if let updated = crop.result(area) { apply(updated) } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(crop.result(area) == nil)
            }.padding(10)
            Divider()
            GeometryReader { geo in
                let page = CGRect(origin:.zero,size:canvas.size)
                let world = focus ? crop.bounds : page.union(crop.bounds)
                let scale = max(0.00001,min((geo.size.width-60)/world.width,(geo.size.height-60)/world.height))*zoom
                ScrollView([.horizontal,.vertical]) {
                    stage(world,scale)
                        .frame(width:world.width*scale,height:world.height*scale)
                        .padding(26)
                        .frame(minWidth:geo.size.width,minHeight:geo.size.height)
                }.background(Color(nsColor:.underPageBackgroundColor))
            }
            Divider()
            HStack {
                if crop.result(area) == nil {
                    Text("选区超出课件允许的尺寸，请缩小范围。").foregroundStyle(.red)
                } else {
                    Text("拖动四角或边缘裁剪，拖动框内移动选区。回车应用，Esc 取消。")
                }
                Spacer()
                Text("保留宽度 \(area.width/crop.full.width,format:.percent.precision(.fractionLength(1))) · 高度 \(area.height/crop.full.height,format:.percent.precision(.fractionLength(1)))")
                    .monospacedDigit()
            }.font(.callout).padding(10)
        }
    }

    func stage(_ world:CGRect,_ scale:CGFloat) -> some View {
        let center = crop.pagePoint(CGPoint(x:crop.limit.midX,y:crop.limit.midY))
        return ZStack(alignment:.topLeading) {
            if !focus {
                SlideSurface(slide:slide,images:images,omittedObject:crop.object.id,hiddenObjects:hidden,canvas:canvas,imageCache:cache)
                    .frame(width:canvas.width*scale,height:canvas.height*scale)
                    .shadow(radius:4)
                    .position(x:(canvas.width/2-world.minX)*scale,y:(canvas.height/2-world.minY)*scale)
                    .allowsHitTesting(false)
            }
            picture(scale)
                .frame(width:crop.limit.width*scale,height:crop.limit.height*scale)
                .scaleEffect(x:crop.fx,y:crop.fy)
                .rotationEffect(.radians(Double(crop.rotation)))
                .position(x:(center.x-world.minX)*scale,y:(center.y-world.minY)*scale)
        }
    }

    func gesture(_ grip:CropGrip,_ scale:CGFloat) -> some Gesture {
        DragGesture(minimumDistance:1,coordinateSpace:.global)
            .onChanged { v in
                let base = start ?? area
                start = base
                area = crop.drag(base,grip,v.translation,scale:scale)
            }
            .onEnded { v in
                if let start { area = crop.drag(start,grip,v.translation,scale:scale) }
                start = nil
            }
    }

    func picture(_ scale:CGFloat) -> some View {
        let box = CGRect(x:(area.minX-crop.limit.minX)*scale,y:(area.minY-crop.limit.minY)*scale,
                         width:area.width*scale,height:area.height*scale)
        return ZStack(alignment:.topLeading) {
            Canvas { graphics,size in
                graphics.withCGContext { cg in
                    var item = crop.object
                    item.pictureCrop = nil; item.presetShape = nil
                    item.pictureAppearance?.angle = 0
                    item.pictureAppearance?.flipHorizontal = false
                    item.pictureAppearance?.flipVertical = false
                    cg.translateBy(x:-crop.limit.minX*scale,y:(crop.full.height-crop.limit.minY)*scale)
                    cg.scaleBy(x:scale,y:-scale)
                    SlideDrawing.drawPicture(item,in:crop.full,images:images,context:cg,
                        cachedPicture:{ data,id in cache.picture(data,id:id,thumbnail:false) })
                }
                var shade = Path(CGRect(origin:.zero,size:size))
                shade.addRect(box)
                graphics.fill(shade,with:.color(.black.opacity(0.52)),style:FillStyle(eoFill:true))
                var grid = Path()
                for i in 1...2 {
                    let x = box.minX+box.width*CGFloat(i)/3
                    let y = box.minY+box.height*CGFloat(i)/3
                    grid.move(to:CGPoint(x:x,y:box.minY)); grid.addLine(to:CGPoint(x:x,y:box.maxY))
                    grid.move(to:CGPoint(x:box.minX,y:y)); grid.addLine(to:CGPoint(x:box.maxX,y:y))
                }
                graphics.stroke(grid,with:.color(.white.opacity(0.7)),lineWidth:0.8)
                graphics.stroke(Path(box),with:.color(.black.opacity(0.7)),lineWidth:3)
                graphics.stroke(Path(box),with:.color(.white),lineWidth:1.5)
            }.allowsHitTesting(false)
            Rectangle().fill(.clear).frame(width:box.width,height:box.height)
                .contentShape(Rectangle()).gesture(gesture(.move,scale))
                .position(x:box.midX,y:box.midY)
            ForEach([CropGrip.n,.s,.w,.e],id:\.self) { grip in
                Color.clear.frame(width:grip.x == 0 ? max(1,box.width-20) : 12,
                                  height:grip.y == 0 ? max(1,box.height-20) : 12)
                    .contentShape(Rectangle()).gesture(gesture(grip,scale))
                    .position(x:box.midX+CGFloat(grip.x)*box.width/2,y:box.midY+CGFloat(grip.y)*box.height/2)
            }
            ForEach(CropGrip.allCases.filter { $0 != .move },id:\.self) { grip in
                let x = box.midX+CGFloat(grip.x)*box.width/2
                let y = box.midY+CGFloat(grip.y)*box.height/2
                RoundedRectangle(cornerRadius:2).fill(Color.black)
                    .overlay(RoundedRectangle(cornerRadius:2).stroke(.white,lineWidth:1.5))
                    .frame(width:grip.x == 0 ? 22 : 10,height:grip.y == 0 ? 22 : 10)
                    .padding(6).contentShape(Rectangle())
                    .gesture(gesture(grip,scale))
                    .position(x:x,y:y)
            }
        }
    }
}
