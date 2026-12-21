import SwiftUI
import AppKit

enum ScholarBar {
    static let size = CGSize(width:400,height:62)
    static func pigment(_ light:String,_ dark:String) -> Color {
        Color(nsColor:NSColor(name:nil) { appearance in
            Palette.color(appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark : light)
        })
    }
    static let paper = pigment("FFFCF4","202F30")
    static let shade = pigment("F5F0E5","192627")
    static let ink = pigment("193E41","EBF3E9")
    static let brass = pigment("AB884E","D2B57E")
    static let seal = pigment("9B392B","FFA493")
    static let jade = pigment("17564F","9DDCD0")
    static let reverse = pigment("FFFDF4","102F2D")
    static let script = Font.custom("Songti SC",size:14).weight(.semibold)

    static func placement(in v:CGRect,node r:CGRect,zoom:CGFloat,blocked:(CGRect)->Bool) -> CGRect {
        let factor = min(1/max(zoom,0.01),v.width/size.width,v.height/size.height)
        let w = size.width*factor,h = size.height*factor
        let x = min(v.maxX-w,max(v.minX,r.midX-w/2))
        let ys = [r.maxY+4*factor,r.minY-h-4*factor,v.maxY-h,v.minY]
        let options = ys.map { CGRect(x:x,y:min(v.maxY-h,max(v.minY,$0)),width:w,height:h) }
        return options.first { !$0.intersects(r) && !blocked($0) } ??
            options.first { !$0.intersects(r) } ?? options[0]
    }
}

private struct BookRule:View {
    var body:some View {
        VStack(spacing:2) {
            Rectangle().frame(width:0.7,height:9)
            Rectangle().frame(width:3.5,height:3.5).rotationEffect(.degrees(45))
            Rectangle().frame(width:0.7,height:9)
        }.foregroundStyle(ScholarBar.brass.opacity(0.8)).frame(width:9)
    }
}

private struct InkButton:ButtonStyle {
    let primary:Bool
    let destructive:Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var hover = false
    func makeBody(configuration:Configuration) -> some View {
        let tint = destructive ? ScholarBar.seal : ScholarBar.ink
        let intensity = configuration.isPressed ? 0.18 : (hover && enabled ? 0.09 : 0)
        return configuration.label
            .foregroundStyle(primary ? ScholarBar.reverse : tint)
            .background {
                RoundedRectangle(cornerRadius:8,style:.continuous)
                    .fill(primary ? ScholarBar.jade : Color.clear)
                    .overlay { RoundedRectangle(cornerRadius:8,style:.continuous).fill((primary ? ScholarBar.reverse : tint).opacity(intensity)) }
            }
            .opacity(enabled ? 1 : 0.36)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .animation(still ? nil : .easeOut(duration:0.12),value:hover)
    }
}

private struct BranchMark:View {
    let sibling:Bool
    var body:some View {
        Canvas { ctx,_ in
            let color = GraphicsContext.Shading.color(ScholarBar.ink)
            var stem = Path()
            if sibling {
                stem.move(to:CGPoint(x:9,y:3.5)); stem.addLine(to:CGPoint(x:3,y:3.5))
                stem.addLine(to:CGPoint(x:3,y:12.5)); stem.addLine(to:CGPoint(x:8,y:12.5))
                ctx.fill(Path(roundedRect:CGRect(x:9,y:1,width:6,height:5),cornerRadius:1.4),with:color)
            } else {
                stem.move(to:CGPoint(x:3.5,y:7)); stem.addLine(to:CGPoint(x:3.5,y:12.5))
                stem.addLine(to:CGPoint(x:9,y:12.5))
                ctx.fill(Path(roundedRect:CGRect(x:9,y:10,width:6,height:5),cornerRadius:1.4),with:color)
            }
            ctx.stroke(stem,with:color,style:StrokeStyle(lineWidth:1.3,lineCap:.round,lineJoin:.round))
            let p = sibling ? CGPoint(x:12,y:12.5) : CGPoint(x:3.5,y:3.5)
            var plus = Path()
            plus.move(to:CGPoint(x:p.x-2.5,y:p.y)); plus.addLine(to:CGPoint(x:p.x+2.5,y:p.y))
            plus.move(to:CGPoint(x:p.x,y:p.y-2.5)); plus.addLine(to:CGPoint(x:p.x,y:p.y+2.5))
            ctx.stroke(plus,with:.color(ScholarBar.seal),style:StrokeStyle(lineWidth:1.5,lineCap:.round))
        }.frame(width:16,height:16).accessibilityHidden(true)
    }
}

struct ScholarTools<Options:View>:View {
    let isRoot:Bool
    let hasKids:Bool
    let folded:Bool
    let edit:()->Void
    let add:(Int)->Void
    let fold:()->Void
    let remove:()->Void
    @ViewBuilder let options:()->Options
    @State private var overMenu = false
    var body:some View {
        HStack(spacing:2) {
            Button(action:edit) {
                Image(systemName:"pencil.line").font(.system(size:16,weight:.medium)).frame(width:32,height:32)
            }.help("编辑节点").accessibilityLabel("编辑节点")
            Button { add(0) } label:{
                HStack(spacing:4) {
                    Image(systemName:"plus").font(.system(size:11,weight:.bold))
                    Text("子级")
                }.frame(width:62,height:32)
            }.buttonStyle(InkButton(primary:true,destructive:false)).help("添加子级（Tab）")
            Button { add(1) } label:{
                HStack(spacing:4) { BranchMark(sibling:true); Text("同级") }.frame(width:54,height:32)
            }.disabled(isRoot).help("添加同级（回车）")
            Button { add(2) } label:{
                HStack(spacing:4) { BranchMark(sibling:false); Text("上级") }.frame(width:54,height:32)
            }.help("插入上级")
            BookRule()
            Button(action:fold) {
                Image(systemName:folded ? "plus.circle" : "minus.circle").font(.system(size:15,weight:.medium)).frame(width:32,height:32)
            }.disabled(!hasKids).help(folded ? "展开分支（空格）" : "折叠分支（空格）")
                .accessibilityLabel(folded ? "展开分支" : "折叠分支")
            Menu { options() } label:{
                HStack(spacing:4) {
                    Image(systemName:"paintbrush").font(.system(size:13))
                    Text("样式").font(ScholarBar.script)
                }.foregroundStyle(ScholarBar.ink)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                .frame(width:70,height:32).tint(ScholarBar.ink)
                .overlay(alignment:.trailing) {
                    Image(systemName:"chevron.down").font(.system(size:9,weight:.bold))
                        .foregroundStyle(ScholarBar.ink).padding(.trailing,3)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .background(ScholarBar.ink.opacity(overMenu ? 0.09 : 0),in:RoundedRectangle(cornerRadius:8))
                .onHover { overMenu = $0 }.help("样式、图片、备注与分支")
            BookRule()
            Button(action:remove) {
                Image(systemName:"trash").font(.system(size:14,weight:.medium)).frame(width:32,height:32)
            }.buttonStyle(InkButton(primary:false,destructive:true)).disabled(isRoot)
                .accessibilityLabel("删除节点，保留下级").help("删除节点，保留下级")
        }
        .font(ScholarBar.script)
        .buttonStyle(InkButton(primary:false,destructive:false))
        .padding(7)
        .background {
            RoundedRectangle(cornerRadius:14,style:.continuous)
                .fill(LinearGradient(colors:[ScholarBar.paper,ScholarBar.shade],startPoint:.top,endPoint:.bottom))
                .overlay { RoundedRectangle(cornerRadius:14,style:.continuous).strokeBorder(ScholarBar.brass.opacity(0.60),lineWidth:0.8) }
                .shadow(color:.black.opacity(0.16),radius:4,y:2)
        }
        .frame(width:ScholarBar.size.width,height:ScholarBar.size.height)
    }
}
