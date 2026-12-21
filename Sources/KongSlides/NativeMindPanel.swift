import SwiftUI
import AppKit
import QuartzCore

private final class CenteredClip:NSClipView {
    override func constrainBoundsRect(_ proposedBounds:NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if rect.width > doc.frame.width { rect.origin.x = (doc.frame.width-rect.width)/2 }
        if rect.height > doc.frame.height { rect.origin.y = (doc.frame.height-rect.height)/2 }
        return rect
    }
}

struct NativeMindPanel:NSViewRepresentable {
    var owner:MindBoard
    var size:CGSize
    let selectedGroup:Set<UUID>
    let snapshot:(Int,UUID,Bool,Double,String,UUID?,UUID?)
    init(owner:MindBoard,size:CGSize) {
        self.owner = owner; self.size = size
        selectedGroup = owner.multi
        snapshot = (owner.revision,owner.selected,owner.editing,owner.zoom,owner.title,owner.wireID,owner.linking)
    }
    func makeNSView(context:Context) -> NSScrollView {
        let scroll = NSScrollView(frame:CGRect(origin:.zero,size:size))
        scroll.contentView = CenteredClip(frame:scroll.bounds)
        scroll.hasHorizontalScroller = true; scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = true
        scroll.backgroundColor = .underPageBackgroundColor
        scroll.allowsMagnification = true
        let doc = MindCanvasView(frame:CGRect(origin:.zero,size:owner.canvas.size))
        scroll.documentView = doc
        doc.start(scroll)
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        (scroll.documentView as? MindCanvasView)?.update(owner,size:size)
    }
    static func dismantleNSView(_ scroll:NSScrollView,coordinator:()) {
        (scroll.documentView as? MindCanvasView)?.stop()
    }
}

private final class InputCorner:NSView {
    var onSize:((CGSize)->Void)?
    var anchor = CGPoint.zero
    var initial = CGSize.zero
    var sign:CGFloat = 1
    override func mouseDown(with event:NSEvent) {
        anchor = superview?.superview?.convert(event.locationInWindow,from:nil) ?? .zero
        initial = superview?.frame.size ?? .zero
    }
    override func mouseDragged(with event:NSEvent) {
        guard let p = superview?.superview?.convert(event.locationInWindow,from:nil) else { return }
        onSize?(CGSize(width:max(118,initial.width+sign*2*(p.x-anchor.x)),
                       height:max(42,initial.height-sign*2*(p.y-anchor.y))))
    }
}
private final class NodeInput:NSTextView {
    weak var board:MindCanvasView?
    override func didChangeText() {
        super.didChangeText()
        board?.typed(string)
    }
    override func keyDown(with event:NSEvent) {
        guard !hasMarkedText(),let board,let owner = board.owner else { super.keyDown(with:event); return }
        switch event.keyCode {
        case 53: owner.editing = false
        case 48: owner.add(0)
        case 36,76:
            if event.modifierFlags.contains(.shift) { insertNewline(nil) }
            else if event.modifierFlags.contains(.command) { owner.finish() }
            else { owner.add(1) }
        default: super.keyDown(with:event)
        }
    }
}

final class MindCanvasView:NSView {
    var owner:MindBoard?
    private var scene:MindScene!
    private var index:MindIndex!
    private var version = -1
    private var generation = 0
    private var pending:Task<Void,Never>?
    private var fit:CGFloat = 1
    private var lastZoom = 0.0
    private var pinching = false
    private var monitor:Any?
    private var space = false, panned = false
    private var pan:CGPoint?
    private var track:NSTrackingArea?
    private let clip = CALayer(), world = CALayer(), edges = CALayer(), cells = CALayer()
    private let heading = CATextLayer(), spine = CALayer(), ring = CALayer(), grip = CALayer(), plus = CATextLayer()
    private var tiles:[UUID:CALayer] = [:]
    private var paths:[UUID:CAShapeLayer] = [:]
    private var art:[UUID:WireArt] = [:]
    private var order:[UUID] = []
    private var chosen:UUID?
    private var linkStart:UUID?
    private let handles = CAShapeLayer()
    private var adjusting:(WireArt,String)?
    private var draft:WireArt?
    private var lastSelection:UUID?
    private let outlines = CAShapeLayer(), marquee = CAShapeLayer()
    private var group = Set<UUID>()
    private var boxBase:Set<UUID>?
    private var boxResult:Set<UUID>?
    private var exitOnClick = false
    private var hover:UUID?
    private var toolbar:NSHostingView<AnyView>?
    private var field:NodeInput?
    private var textScroll:NSScrollView?
    private var preferredInput:CGSize?
    private var editingID:UUID?
    private var drag:BranchDrag?
    private var shifted = CGPoint.zero
    private var destination:Int?
    private var sizing:CGRect?
    private var startPoint = CGPoint.zero
    private var moved = false
    private var click:UUID?
    private var timer:Timer?
    private var pointer:CGPoint?
    private var cache = SlideImageCache()
    override var acceptsFirstResponder:Bool { true }

    func start(_ scroll:NSScrollView) {
        wantsLayer = true
        layer?.addSublayer(clip); clip.masksToBounds = true
        clip.addSublayer(world); world.anchorPoint = .zero
        world.bounds = CGRect(x:0,y:0,width:960,height:540)
        world.backgroundColor = NSColor.white.cgColor
        world.masksToBounds = true
        for l in [spine,edges,cells,heading,ring,grip,plus,handles,outlines,marquee] as [CALayer] { world.addSublayer(l) }
        handles.frame = world.bounds
        handles.strokeColor = NSColor.systemBlue.cgColor; handles.fillColor = NSColor.white.cgColor; handles.lineWidth = 1.6
        for l in [outlines,marquee] {
            l.frame = world.bounds; l.strokeColor = NSColor.systemBlue.cgColor
            l.lineWidth = 2; l.fillColor = nil
        }
        marquee.lineDashPattern = [5,3]; marquee.fillColor = NSColor.systemBlue.withAlphaComponent(0.09).cgColor
        edges.frame = world.bounds; cells.frame = world.bounds
        spine.backgroundColor = Palette.color("526B73").cgColor
        heading.alignmentMode = .center; heading.fontSize = 27
        heading.foregroundColor = Palette.color("203749").cgColor
        heading.frame = CGRect(x:20,y:469,width:920,height:46); heading.contentsScale = 2
        ring.borderColor = NSColor.systemBlue.cgColor; ring.borderWidth = 2.4; ring.cornerRadius = 10
        grip.backgroundColor = NSColor.white.cgColor; grip.borderWidth = 2; grip.borderColor = NSColor.systemBlue.cgColor
        plus.string = "+"; plus.alignmentMode = .center; plus.fontSize = 17; plus.contentsScale = 2
        plus.backgroundColor = NSColor.systemBlue.cgColor; plus.foregroundColor = NSColor.white.cgColor; plus.cornerRadius = 10
        plus.isHidden = true
        let nc = NotificationCenter.default
        scroll.contentView.postsBoundsChangedNotifications = true
        nc.addObserver(self,selector:#selector(scrolled),name:NSView.boundsDidChangeNotification,object:scroll.contentView)
        nc.addObserver(self,selector:#selector(pinched),name:NSScrollView.didEndLiveMagnifyNotification,object:scroll)
        nc.addObserver(self,selector:#selector(startPinch),name:NSScrollView.willStartLiveMagnifyNotification,object:scroll)
        nc.addObserver(self,selector:#selector(lostKey),name:NSWindow.didResignKeyNotification,object:nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.keyUp]) { [weak self] e in
            guard let self,let w = self.window,w === e.window,w.attachedSheet == nil,
                  e.keyCode == 49,!(w.firstResponder is NSTextView), self.owner?.dataOpen == false,
                  self.owner?.multi.isEmpty == true,self.owner?.wireID == nil,self.owner?.linking == nil,self.owner?.noteOpen == false,e.modifierFlags.intersection([.command,.control,.option]).isEmpty else { return e }
            if e.type == .keyDown {
                if !e.isARepeat { self.space = true; self.panned = false }
            } else {
                if self.space && !self.panned { self.owner?.style { $0.folded.toggle() } }
                self.space = false; self.pan = nil
            }
            return nil
        }
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; pending?.cancel(); timer?.invalidate(); timer = nil
        NotificationCenter.default.removeObserver(self)
        owner = nil; field?.board = nil
    }
    @objc private func lostKey(_ n:Notification) {
        if n.object as? NSWindow === window { space = false; pan = nil; timer?.invalidate(); timer = nil }
    }
    @objc private func startPinch(_ n:Notification) { pinching = true }
    @objc private func pinched(_ n:Notification) {
        pinching = false
        if let scroll = enclosingScrollView {
            lastZoom = max(1,min(8,scroll.magnification/fit)); owner?.zoom = lastZoom
        }
    }
    @objc private func scrolled(_ n:Notification) {
        guard scene != nil else { return }
        quiet { syncVisible(false); placeTools(); if let chosen { showHandles(draft ?? art[chosen]) } }
    }
    func quiet(_ block:()->Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); block(); CATransaction.commit()
    }
    func update(_ next:MindBoard,size:CGSize) {
        guard let scroll = enclosingScrollView else { return }
        owner = next
        let scale = max(0.05,min((size.width-24)/bounds.width,(size.height-24)/bounds.height))
        if !pinching && (fit != scale || lastZoom != next.zoom) {
            fit = scale; lastZoom = next.zoom
            scroll.maxMagnification = max(8,fit*8); scroll.minMagnification = fit
            scroll.maxMagnification = fit*8
            let center = next.zoom == 1 ? CGPoint(x:bounds.midX,y:bounds.midY) : CGPoint(x:visibleRect.midX,y:visibleRect.midY)
            scroll.setMagnification(fit*next.zoom,centeredAt:center)
        }
        if version != next.revision || scene == nil || scene.title != next.title {
            generation += 1; pending?.cancel(); pending = nil
            let ticket = generation
            version = next.revision
            let tree = next.tree,title = next.title
            if tree.nodes.count > 250 && scene != nil && !next.editing {
                pending = Task { @MainActor [weak self] in
                    let output = await Task.detached(priority:.userInitiated) {
                        let layout = MindScene(tree,title:title)
                        return (layout,layout.routedWires())
                    }.value
                    guard !Task.isCancelled,let self,self.generation == ticket else { return }
                    self.pending = nil; self.install(output.0,planned:output.1)
                }
            } else { install(MindScene(tree,title:title)) }
        } else if scene != nil && (group != next.multi || chosen != next.wireID || linkStart != next.linking || lastSelection != next.selected || editingID != (next.editing ? next.selected : nil)) {
            quiet { selection() }
        }
    }
    override func draw(_ dirtyRect:NSRect) {
        guard let owner,let cg = NSGraphicsContext.current?.cgContext else { return }
        var slide = owner.page
        slide.objects.removeAll { $0.id == owner.object.id }
        SlideDrawing.draw(slide,images:owner.images,in:cg,canvas:owner.canvas,cachedPicture:{ [cache] data,id in cache.picture(data,id:id,thumbnail:false) })
    }
    func install(_ value:MindScene,planned:[WireArt]? = nil) {
        guard let owner else { return }
        timer?.invalidate(); timer = nil
        if drag != nil {
            for tile in tiles.values { tile.zPosition = 0 }
            ring.borderColor = NSColor.systemBlue.cgColor
            drag = nil; destination = nil; click = nil
        }
        let repeatParent = plus.isHidden ? nil : hover
        plus.isHidden = true; hover = nil
        let was = scene
        let previous = index
        let duration = was == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.0 :
            (was?.layout != value.layout ? 0.25 : (value.nodes.count < (was?.nodes.count ?? 0) ? 0.18 : 0.20))
        scene = value; index = MindIndex(value)
        adjusting = nil; draft = nil
        let wires = planned ?? value.routedWires()
        let oldArt = art
        order = wires.map { $0.key.id }
        art = Dictionary(uniqueKeysWithValues:wires.map { ($0.key.id,$0) })
        let o = owner.object, geom = ChartCoordinates(o)
        quiet {
            clip.bounds = geom.rect
            clip.position = CGPoint(x:o.frame.midX,y:bounds.height-o.frame.midY)
            clip.setAffineTransform(CGAffineTransform(rotationAngle:-geom.rotation).scaledBy(x:geom.sx,y:geom.sy))
            world.position = geom.content.origin
            world.setAffineTransform(CGAffineTransform(scaleX:geom.content.width/960,y:geom.content.height/540))
            heading.string = scene.title
            spine.isHidden = scene.layout != .fish
            if let r = scene.boxes.first { spine.frame = CGRect(x:r.midX,y:r.midY-2,width:max(1,935-r.midX),height:4) }
            for id in Array(tiles.keys) where index.ids[id] == nil {
                if let layer = tiles.removeValue(forKey:id) {
                    fadeOut(layer,duration:min(0.12,duration))
                }
            }
            for id in Array(paths.keys) where art[id] == nil {
                paths.removeValue(forKey:id)?.removeFromSuperlayer()
            }
            for (id,layer) in tiles {
                guard let i = index.ids[id],let j = previous?.ids[id],let was else { continue }
                if was.nodes[j] != scene.nodes[i] || was.boxes[j].size != scene.boxes[i].size ||
                    was.tint(j) != scene.tint(i) || was.expandable.contains(id) != scene.expandable.contains(id) {
                    layer.contents = nil
                }
            }
            syncVisible(true,duration:duration,existing:oldArt)
            selection()
            if let id = repeatParent,let i = index.ids[id],owner.editing,owner.node.parent == id,
               chosen == nil,linkStart == nil { showPlus(i) }
        }
    }

    func fadeOut(_ tile:CALayer,duration:Double) {
        guard duration > 0 else { tile.removeFromSuperlayer();return }
        let a = CABasicAnimation(keyPath:"opacity"); a.fromValue = 1; a.toValue = 0; a.duration = duration
        tile.opacity = 0; tile.add(a,forKey:"out")
        DispatchQueue.main.asyncAfter(deadline:.now()+duration) { tile.removeFromSuperlayer() }
    }
    func animate(_ layer:CALayer,_ key:String,_ old:Any?,_ new:Any,_ duration:Double) {
        guard duration > 0,let old else { return }
        let a = CABasicAnimation(keyPath:key); a.fromValue = old; a.toValue = new
        a.duration = duration; a.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
        layer.add(a,forKey:key)
    }
    var graphVisible:CGRect {
        guard let layer else { return world.bounds }
        return world.convert(visibleRect,from:layer).insetBy(dx:-24,dy:-24)
    }
    func syncVisible(_ changed:Bool,duration:Double = 0,existing:[UUID:WireArt] = [:]) {
        let region = graphVisible
        for i in scene.nodes.indices {
            let id = scene.nodes[i].id,r = scene.boxes[i]
            if region.intersects(r) || id == owner?.selected || drag?.skipped.contains(i) == true {
                if changed || tiles[id] == nil { position(i,duration:duration) }
            } else { tiles.removeValue(forKey:id)?.removeFromSuperlayer() }
        }
        for id in order {
            guard let wire = art[id] else { continue }
            if wire.path.boundingBoxOfPath.insetBy(dx:-12,dy:-12).intersects(region) || wire.caption.intersects(region) || id == chosen {
                if changed || paths[id] == nil {
                    if paths[id] != nil,let old = existing[id],old.points == wire.points,old.ink == wire.ink,old.weight == wire.weight,old.format == wire.format,old.caption == wire.caption { continue }
                    displayWire(wire)
                }
            } else { paths.removeValue(forKey:id)?.removeFromSuperlayer() }
        }
    }
    func position(_ i:Int,duration:Double = 0) {
        let id = scene.nodes[i].id, r = scene.boxes[i]
        let tile = tiles[id] ?? CALayer()
        if tile.superlayer == nil {
            cells.addSublayer(tile); tiles[id] = tile
            animate(tile,"opacity",0,1,min(duration,0.15))
        } else if duration > 0 && tile.position != CGPoint(x:r.midX,y:r.midY) {
            let before = tile.presentation()?.position ?? tile.position
            animate(tile,"position",before,CGPoint(x:r.midX,y:r.midY),duration)
        }
        if tile.frame != r { tile.frame = r }
        guard tile.contents == nil else { return }
        let scale = min(4.0,1440/max(r.width,r.height))
        let w = max(1,Int(ceil(r.width*scale))),h = max(1,Int(ceil(r.height*scale)))
        guard let cg = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        cg.scaleBy(x:CGFloat(w)/r.width,y:CGFloat(h)/r.height)
        cg.translateBy(x:-r.minX,y:-r.minY)
        scene.draw(cg,only:i)
        tile.contents = cg.makeImage()
    }
    func displayWire(_ wire:WireArt) {
        let id = wire.key.id
        let edge = paths[id] ?? CAShapeLayer()
        if edge.superlayer == nil {
            edge.frame = world.bounds; edge.fillColor = nil
            edges.addSublayer(edge); paths[id] = edge
        }
        wire.configure(edge)
    }
    func refreshWires(_ moved:Set<Int>) {
        for id in order {
            guard let k = art[id]?.key,moved.contains(k.a) || moved.contains(k.b) else { continue }
            let wire = WireArt(scene,k)
            art[id] = wire; displayWire(wire)
        }
    }
    func docRect(_ r:CGRect) -> CGRect { world.convert(r,to:layer) }
    func selection() {
        guard let owner else { return }
        let id = owner.selected
        if editingID != (owner.editing ? id : nil) {
            field?.board = nil; textScroll?.removeFromSuperview(); textScroll = nil; field = nil; editingID = nil
        }
        group = owner.multi; drawGroup(group)
        lastSelection = id
        chosen = owner.wireID; linkStart = owner.linking; showHandles(chosen.flatMap { art[$0] })
        guard let i = index.ids[id] else { ring.isHidden = true; grip.isHidden = true; toolbar?.isHidden = true;return }
        if tiles[id] == nil { position(i) }
        let box = scene.boxes[i]
        ring.isHidden = !group.isEmpty || chosen != nil; ring.frame = box.insetBy(dx:-2,dy:-2)
        grip.frame = CGRect(x:box.maxX-5,y:box.minY-5,width:10,height:10)
        grip.isHidden = !group.isEmpty || owner.editing || chosen != nil || linkStart != nil
        if owner.editing && field == nil {
            editingID = id
            let sc = NSScrollView()
            sc.drawsBackground = true; sc.backgroundColor = Palette.color(scene.tint(i))
            sc.wantsLayer = true; sc.layer?.cornerRadius = 9
            let f = NodeInput(frame:NSRect(x:0,y:0,width:100,height:40))
            f.isRichText = false; f.isHorizontallyResizable = false; f.isVerticallyResizable = true
            f.textContainer?.widthTracksTextView = true; f.autoresizingMask = [.width]
            f.drawsBackground = false; f.focusRingType = .none; f.allowsUndo = true
            let n = scene.nodes[i]
            f.textColor = Palette.color(n.ink); f.insertionPointColor = Palette.color(n.ink)
            let fontSize = max(13,min(40,n.size*owner.object.width/960))
            f.font = NSFont(name:n.font,size:fontSize) ?? NSFont.systemFont(ofSize:fontSize,weight:n.bold ? .bold : .medium)
            f.string = owner.input; f.alignment = .center; f.board = self
            sc.documentView = f; field = f; textScroll = sc; addSubview(sc)
            for top in [true,false] {
                let corner = InputCorner(frame:CGRect(x:0,y:0,width:12,height:12))
                corner.sign = top ? -1 : 1
                corner.wantsLayer = true; corner.layer?.backgroundColor = NSColor.systemBlue.cgColor
                corner.layer?.cornerRadius = 5
                corner.onSize = { [weak self] size in
                    guard let self,let k = self.index.ids[id],let field = self.field else { return }
                    self.preferredInput = size; self.resizeInput(k,field.string)
                }
                sc.addSubview(corner)
            }
            resizeInput(i,owner.input)
            scrollToVisible(sc.frame.insetBy(dx:-20,dy:-20))
            DispatchQueue.main.async { [weak self,weak f] in
                guard let self,let f,self.field === f else { return }
                self.window?.makeFirstResponder(f); f.selectAll(nil)
            }
        } else if let f = field { resizeInput(i,f.string) }
        if !owner.editing {
            let root = AnyView(owner.floating(scene.expandable.contains(id)))
            if let toolbar { toolbar.rootView = root }
            else { let host = NSHostingView(rootView:root); toolbar = host; addSubview(host) }
        }
        placeTools()
    }
    func resizeInput(_ i:Int,_ text:String) {
        guard let sc = textScroll,let f = field else { return }
        let r = docRect(scene.boxes[i])
        let ideal = NodeMetrics.size(text,node:scene.nodes[i],root:i == 0)
        let w = min(bounds.width,preferredInput?.width ?? max(118,r.width,ideal.width))
        let h = min(bounds.height,preferredInput?.height ?? max(42,r.height,ideal.height))
        sc.frame = CGRect(x:min(bounds.width-w,max(0,r.midX-w/2)),y:min(bounds.height-h,max(0,r.midY-h/2)),width:w,height:h)
        for c in sc.subviews.compactMap({ $0 as? InputCorner }) {
            let top = c.sign < 0
            c.setFrameOrigin(CGPoint(x:top ? 1 : w-13,y:top == sc.isFlipped ? 1 : h-13))
        }
        f.textContainerInset = NSSize(width:8,height:6)
        f.setFrameSize(NSSize(width:w,height:max(h,f.frame.height)))
        f.scrollRangeToVisible(f.selectedRange())
    }
    func typed(_ value:String) {
        guard let editingID,let i = index.ids[editingID] else { return }
        owner?.input = value
        resizeInput(i,value)
    }
    func placeTools() {
        guard let toolbar,let id = lastSelection,let i = index?.ids[id] else { return }
        toolbar.isHidden = !group.isEmpty || chosen != nil || linkStart != nil || editingID != nil || drag != nil || sizing != nil
        guard !toolbar.isHidden else { return }
        let v = visibleRect,r = docRect(scene.boxes[i])
        guard v.intersects(r) else { toolbar.isHidden = true;return }
        let scale = enclosingScrollView?.magnification ?? 1
        let w = 338/scale,h = 50/scale
        let x = min(v.maxX-w,max(v.minX,r.midX-w/2))
        let above = CGRect(x:x,y:r.maxY+8/scale,width:w,height:h)
        let below = CGRect(x:x,y:r.minY-h-8/scale,width:w,height:h)
        let candidates = [above,below,CGRect(x:x,y:v.maxY-h,width:w,height:h),CGRect(x:x,y:v.minY,width:w,height:h)]
        let rect = candidates.first { option in
            let area = world.convert(option,from:layer)
            return v.contains(option) && !scene.boxes.contains(where:{ $0.intersects(area) })
        } ?? (v.contains(above) ? above : below)
        toolbar.frame = rect; toolbar.bounds = CGRect(x:0,y:0,width:338,height:50)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let track { removeTrackingArea(track) }
        let area = NSTrackingArea(rect:.zero,options:[.mouseMoved,.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self)
        addTrackingArea(area); track = area
    }
    func pointInMap(_ windowPoint:CGPoint) -> CGPoint {
        world.convert(convert(windowPoint,from:nil),from:layer)
    }
    func hit(_ p:CGPoint) -> Int? {
        guard scene != nil else { return nil }
        return scene.boxes.lastIndex(where:{$0.contains(p)})
    }
    private func drawGroup(_ ids:Set<UUID>) {
        let path = CGMutablePath()
        for id in ids {
            if let i = index.ids[id] {
                path.addRoundedRect(in:scene.boxes[i].insetBy(dx:-2,dy:-2),cornerWidth:8,cornerHeight:8)
            }
        }
        outlines.path = path
        if !ids.isEmpty { plus.isHidden = true }
    }
    static func plusFrame(_ r:CGRect) -> CGRect {
        CGRect(x:min(939,r.maxX-4),y:r.midY-10,width:20,height:20)
    }
    private func showPlus(_ i:Int) {
        hover = scene.nodes[i].id
        plus.frame = Self.plusFrame(scene.boxes[i])
        plus.isHidden = false
    }
    override func mouseMoved(with event:NSEvent) {
        guard scene != nil,group.isEmpty,boxBase == nil,chosen == nil,linkStart == nil,drag == nil,owner?.dataOpen == false else { return }
        let p = pointInMap(event.locationInWindow)
        if !plus.isHidden && plus.frame.insetBy(dx:-5,dy:-5).contains(p) { return }
        quiet {
            guard let i = hit(p) else { plus.isHidden = true;hover = nil;return }
            guard scene.nodes[i].id != editingID else { plus.isHidden = true; hover = nil; return }
            showPlus(i)
        }
    }
    override func mouseExited(with event:NSEvent) { plus.isHidden = true; hover = nil }
    var knobSize:CGFloat {
        let scale = max(0.01,docRect(CGRect(x:0,y:0,width:1,height:1)).width*(enclosingScrollView?.magnification ?? 1))
        return min(12,max(2,5/scale))
    }
    func wireAt(_ p:CGPoint) -> UUID? {
        let pad = knobSize
        return order.reversed().first { art[$0]?.hit(p,pad:pad) == true }
    }
    func nearHandle(_ wire:WireArt,_ p:CGPoint) -> String? {
        let limit = knobSize*1.6
        return ["c","d","m","s","t"].first { key in
            guard let q = wire.controls[key] else { return false }
            return hypot(q.x-p.x,q.y-p.y) <= limit
        }
    }
    func showHandles(_ wire:WireArt?) {
        handles.sublayers?.forEach { $0.removeFromSuperlayer() }
        handles.path = nil
        guard let wire else { return }
        plus.isHidden = true
        let guide = CAShapeLayer(), lines = CGMutablePath()
        guide.frame = handles.bounds; guide.strokeColor = NSColor.systemBlue.withAlphaComponent(0.6).cgColor
        guide.lineWidth = knobSize*0.28; guide.lineDashPattern = [3,3]; guide.fillColor = nil
        for (a,b) in [("s","c"),("t","d")] {
            if let x = wire.controls[a],let y = wire.controls[b] { lines.move(to:x); lines.addLine(to:y) }
        }
        lines.addPath(wire.path); guide.path = lines; handles.addSublayer(guide)
        let dots = CGMutablePath(),r = knobSize
        for p in wire.controls.values { dots.addEllipse(in:CGRect(x:p.x-r,y:p.y-r,width:r*2,height:r*2)) }
        handles.path = dots; handles.lineWidth = r*0.4
    }
    override func rightMouseDown(with event:NSEvent) {
        guard let owner,scene != nil,!owner.dataOpen else { return }
        let p = pointInMap(event.locationInWindow)
        guard let id = wireAt(p) else { super.rightMouseDown(with:event);return }
        owner.selectWire(id)
        let menu = NSMenu()
        for name in ["编辑连线属性","编辑关系文字","恢复自动路径","删除关联线"] {
            if name == "删除关联线" && art[id]?.key.relation != true { continue }
            let item = menu.addItem(withTitle:name,action:#selector(wireAction(_:)),keyEquivalent:"")
            item.target = self; item.representedObject = id
        }
        NSMenu.popUpContextMenu(menu,with:event,for:self)
    }
    @objc private func wireAction(_ item:NSMenuItem) {
        guard let owner,let id = item.representedObject as? UUID else { return }
        switch item.title {
        case "删除关联线":owner.deleteLink()
        case "恢复自动路径":owner.resetWire(id)
        default:owner.selectWire(id,label:item.title == "编辑关系文字")
        }
    }
    override func mouseDown(with event:NSEvent) {
        guard let owner,scene != nil,!owner.dataOpen else { return }
        // The button overlays the first outgoing edge. Resolve it against the
        // visible frame and stable parent ID before wire picking or relayout.
        boxBase = nil; boxResult = nil; exitOnClick = false; marquee.path = nil
        let additive = !event.modifierFlags.intersection([.shift,.command]).isEmpty
        if !additive,!space,owner.linking == nil,owner.wireID == nil,!plus.isHidden,
           let parent = hover,plus.frame.contains(pointInMap(event.locationInWindow)) {
            moved = false; click = nil
            owner.add(0,under:parent)
            return
        }
        if pending != nil {
            generation += 1; pending?.cancel(); pending = nil; install(MindScene(owner.tree,title:owner.title))
        }
        if space { pan = event.locationInWindow; panned = true;return }
        let p = pointInMap(event.locationInWindow)
        moved = false; click = nil; startPoint = p
        if owner.linking != nil {
            if let i = hit(p) { owner.completeLink(scene.nodes[i].id) }
            else { owner.linking = nil }
            return
        }
        if additive,let i = hit(p),i != 0 {
            var ids = owner.multi.isEmpty ? Set([owner.selected]) : owner.multi
            let id = scene.nodes[i].id
            if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
            owner.chooseNodes(ids,primary:id)
            return
        }
        if let id = chosen,let wire = art[id],let control = nearHandle(wire,p) {
            if event.clickCount == 2 { owner.resetWire(id) }
            else { adjusting = (wire,control); draft = nil }
            return
        }
        if !additive,hit(p) == nil,let id = wireAt(p) {
            window?.makeFirstResponder(self)
            let editLabel = event.clickCount == 2 && (art[id]?.key.relation == true || art[id]?.caption.contains(p) == true)
            owner.selectWire(id,label:editLabel)
            if event.clickCount == 2 { if !editLabel { owner.resetWire(id) } }
            else if let wire = art[id],wire.format.elbow { adjusting = (wire,"m") }
            return
        }
        if owner.wireID != nil { owner.wireID = nil; if hit(p) == nil { return } }
        plus.isHidden = true
        if !grip.isHidden,grip.frame.insetBy(dx:-3,dy:-3).contains(p),let i = index.ids[owner.selected] {
            if event.clickCount == 2 { owner.style { $0.customSize = nil };return }
            sizing = scene.boxes[i];return
        }
        let wasEditing = owner.editing
        owner.finish();window?.makeFirstResponder(self)
        if let i = hit(p) {
            let id = scene.nodes[i].id
            if !owner.multi.contains(id) || event.modifierFlags.contains(.option) { owner.multi = [] }
            owner.selected = id; click = id
            if event.clickCount == 2 { owner.edit(id) }
            else if event.modifierFlags.contains(.option) { owner.style { $0.folded.toggle() } }
        } else if event.clickCount == 2 && world.bounds.contains(p) {
            owner.create(at:p)
        } else {
            boxBase = additive ? (owner.multi.isEmpty ? Set([owner.selected]) : owner.multi) : []
            exitOnClick = !additive && !wasEditing && !world.bounds.contains(p) && owner.multi.isEmpty
        }
    }
    override func mouseDragged(with event:NSEvent) {
        if let last = pan,let sc = enclosingScrollView {
            let point = event.locationInWindow
            let mag = sc.magnification
            let v = sc.contentView
            v.scroll(to:CGPoint(x:v.bounds.minX-(point.x-last.x)/mag,y:v.bounds.minY-(point.y-last.y)/mag))
            sc.reflectScrolledClipView(v); pan = point;return
        }
        guard let owner,scene != nil else { return }
        let p = pointInMap(event.locationInWindow)
        if let base = boxBase {
            guard hypot(p.x-startPoint.x,p.y-startPoint.y) > 2 || boxResult != nil else { return }
            let rect = CGRect(x:min(p.x,startPoint.x),y:min(p.y,startPoint.y),width:abs(p.x-startPoint.x),height:abs(p.y-startPoint.y))
            var ids = base
            for i in scene.nodes.indices.dropFirst() where rect.intersects(scene.boxes[i]) { ids.insert(scene.nodes[i].id) }
            boxResult = ids
            quiet {
                toolbar?.isHidden = true; ring.isHidden = true; grip.isHidden = true
                marquee.path = CGPath(rect:rect,transform:nil); drawGroup(ids)
            }
            return
        }
        if let (wire,h) = adjusting {
            let f = wire.moved(h,to:CGPoint(x:min(960,max(0,p.x)),y:min(540,max(0,p.y))),scene:scene)
            let next = WireArt(scene,wire.key,override:f)
            draft = next
            quiet { displayWire(next); showHandles(next) }
            return
        }
        if let r = sizing,let i = index.ids[owner.selected] {
            let w = max(24,min(960,r.width+2*(p.x-startPoint.x)))
            let h = max(16,min(540,r.height-2*(p.y-startPoint.y)))
            quiet {
                scene.boxes[i] = CGRect(x:max(0,min(960-w,r.midX-w/2)),y:max(0,min(540-h,r.midY-h/2)),width:w,height:h)
                refreshWires([i]); position(i); ring.frame = scene.boxes[i].insetBy(dx:-2,dy:-2)
                grip.position = CGPoint(x:scene.boxes[i].maxX,y:scene.boxes[i].minY)
                toolbar?.isHidden = true
            }
            return
        }
        guard let click,let i = index.ids[click],!owner.editing else { return }
        if drag == nil {
            guard hypot(p.x-startPoint.x,p.y-startPoint.y)>2 else { return }
            drag = BranchDrag(i,startPoint,scene,index,also:owner.multi)
            toolbar?.isHidden = true; grip.isHidden = true
            shifted = .zero; moved = true
            for j in drag!.moving {
                tiles[scene.nodes[j].id]?.removeAllAnimations()
                paths[scene.nodes[j].id]?.removeAllAnimations()
                tiles[scene.nodes[j].id]?.zPosition = 2
            }
        }
        pointer = event.locationInWindow; trackDrag()
        if timer == nil {
            let t = Timer(timeInterval:1.0/60,target:self,selector:#selector(edgeScroll),userInfo:nil,repeats:true)
            timer = t; RunLoop.main.add(t,forMode:.common)
        }
    }
    @objc private func edgeScroll() {
        guard let pointer,drag != nil,let scroll = enclosingScrollView else { return }
        let p = convert(pointer,from:nil),v = visibleRect
        let step = 10/scroll.magnification, margin = 30/scroll.magnification
        let x:CGFloat = p.x < v.minX+margin ? -step : (p.x > v.maxX-margin ? step : 0)
        let y:CGFloat = p.y < v.minY+margin ? -step : (p.y > v.maxY-margin ? step : 0)
        guard x != 0 || y != 0 else { return }
        scroll.contentView.scroll(to:CGPoint(x:v.minX+x,y:v.minY+y))
        scroll.reflectScrolledClipView(scroll.contentView)
        if visibleRect != v { trackDrag() }
    }
    func trackDrag() {
        guard let drag,let pointer else { return }
        let p = pointInMap(pointer)
        let aim = !group.isEmpty || drag.root == 0 ? nil : drag.target(p,scene)
        destination = aim
        let offset = drag.shift(p,scene,tolerance:4/(enclosingScrollView?.magnification ?? 1))
        let dx = offset.x-shifted.x,dy = offset.y-shifted.y
        shifted = offset
        quiet {
            for j in drag.moving { scene.boxes[j] = scene.boxes[j].offsetBy(dx:dx,dy:dy) }
            let region = graphVisible
            for j in drag.moving {
                if tiles[scene.nodes[j].id] != nil || region.intersects(scene.boxes[j]) { position(j) }
            }
            if !group.isEmpty { drawGroup(group) }
            refreshWires(drag.skipped)
            ring.frame = scene.boxes[aim ?? drag.root].insetBy(dx:-3,dy:-3)
            ring.borderColor = (aim == nil ? NSColor.systemBlue : NSColor.systemGreen).cgColor
        }
    }
    override func mouseUp(with event:NSEvent) {
        timer?.invalidate();timer = nil;pointer = nil
        defer { drag = nil; destination = nil; sizing = nil; click = nil; pan = nil }
        guard let owner else { return }
        if boxBase != nil {
            boxBase = nil; marquee.path = nil
            if let ids = boxResult { owner.chooseNodes(ids) }
            else if exitOnClick { owner.save(); return }
            else if event.modifierFlags.intersection([.shift,.command]).isEmpty { owner.multi = [] }
            boxResult = nil; quiet { selection() }; return
        }
        if !moved,let click,owner.multi.contains(click) { owner.multi = [] }
        if adjusting != nil {
            adjusting = nil
            if let next = draft {
                draft = nil
                owner.update { $0.setWire(next.key.id,next.format) }
            }
            return
        }
        if sizing != nil,let i = index.ids[owner.selected] {
            let size = scene.boxes[i].size
            tiles[owner.selected]?.contents = nil; position(i)
            owner.style { $0.customSize = size }
            toolbar?.isHidden = false
            return
        }
        guard let drag,moved else { return }
        for j in drag.moving { tiles[scene.nodes[j].id]?.zPosition = 0 }
        ring.borderColor = NSColor.systemBlue.cgColor
        let id = scene.nodes[drag.root].id
        let target = destination.map { scene.nodes[$0].id }
        let positions = Dictionary(uniqueKeysWithValues:drag.moving.map { i in
            (scene.nodes[i].id,CGPoint(x:scene.boxes[i].midX,y:scene.boxes[i].midY))
        })
        owner.update { tree in
            if let target,drag.root != 0 { _ = tree.attachBranch(id,to:target) }
            else {
                for i in tree.nodes.indices {
                    if let center = positions[tree.nodes[i].id] { tree.nodes[i].point = center }
                }
            }
        }
        self.drag = nil
        if owner.revision == version { install(MindScene(owner.tree,title:owner.title)) }
    }
}
