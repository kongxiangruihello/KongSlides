import AppKit
import SwiftUI

struct StyleMenuTrigger:NSViewRepresentable {
    let build:()->NSMenu
    final class Trigger:NSButton {
        var build:(()->NSMenu)?
        @objc func showMenu(_ sender:Any?) {
            guard let menu = build?() else { return }
            menu.popUp(positioning:nil,at:NSPoint(x:0,y:isFlipped ? bounds.maxY+3 : -3),in:self)
        }
    }
    func makeNSView(context:Context) -> Trigger {
        let v = Trigger(frame:.zero)
        v.title = ""; v.isBordered = false; v.isTransparent = true
        v.target = v; v.action = #selector(Trigger.showMenu(_:))
        v.setAccessibilityLabel("样式、图片、备注与分支")
        v.toolTip = "样式、图片、备注与分支"
        return v
    }
    func updateNSView(_ v:Trigger,context:Context) { v.build = build }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:Trigger,context:Context) -> CGSize? {
        CGSize(width:proposal.width ?? 70,height:proposal.height ?? 32)
    }
}

@MainActor private final class NodeCommand:NSObject {
    let run:()->Void
    init(_ run:@escaping ()->Void) { self.run = run }
    @objc func invoke(_ sender:NSMenuItem) { run() }
}

extension MindBoard {
    func nodeMenu(_ hasKids:Bool) -> NSMenu {
        let menu = NSMenu(title:"样式")
        menu.autoenablesItems = false
        let id = selected,n = node
        func action(_ name:String,in parent:NSMenu? = nil,enabled:Bool = true,checked:Bool = false,_ run:@escaping ()->Void) {
            let target = NodeCommand { guard selected == id else { return }; run() }
            let item = (parent ?? menu).addItem(withTitle:name,action:#selector(NodeCommand.invoke(_:)),keyEquivalent:"")
            // NSMenuItem.target is weak. Keep the command alive across submenu tracking.
            item.representedObject = target; item.target = target
            item.isEnabled = enabled; item.state = checked ? .on : .off
        }
        func pick(_ title:String,_ values:[String],_ current:String?,enabled:Bool = true,
                  labels:[String:String] = [:],_ apply:@escaping (String)->Void) {
            let parent = menu.addItem(withTitle:title,action:nil,keyEquivalent:"")
            let child = NSMenu(title:title); child.autoenablesItems = false
            parent.submenu = child; parent.isEnabled = enabled
            for value in values {
                action(labels[value] ?? value,in:child,checked:current == value) { apply(value) }
            }
        }
        action("选中全部直接子级",enabled:hasKids,selectChildren)
        action("从此节点添加关联线",startLink)
        if n.parent != nil { action("编辑上级连线") { selectWire(id) } }
        action("复制分支",copyBranch)
        action("粘贴为子级",pasteBranch)
        action("恢复节点自动尺寸") { style { $0.customSize = nil } }
        action("取消手动定位") { style { $0.point = nil } }
        menu.addItem(.separator())
        pick("字体",["","Songti SC","PingFang SC","Kaiti SC","Helvetica"],n.font,labels:["":"系统字体"]) { f in style { $0.font = f } }
        pick("字号",["12","16","20","24","28","32","40","48"],String(Int(n.size))) { v in
            if let size = Double(v) { style { $0.size = size } }
        }
        action(n.bold ? "取消加粗" : "加粗") { style { $0.bold.toggle() } }
        let colors = ["203749","286365","AE4939","356A9D","80537C","D09C32","FFFFFF","000000"]
        let names = ["203749":"墨蓝","286365":"青绿","AE4939":"朱红","356A9D":"群青","80537C":"紫","D09C32":"金","FFFFFF":"白","000000":"黑"]
        pick("背景",colors,n.fill,labels:names) { c in style { $0.fill = c } }
        pick("文字",colors,n.ink,labels:names) { c in style { $0.ink = c } }
        pick("边框",colors,n.border,labels:names) { c in style { $0.border = c } }
        action("移除边框") { style { $0.border = nil } }
        pick("形状",["圆角","方形","胶囊"],n.shape) { v in style { $0.shape = v } }
        let wire = tree.format(id)
        let hasWire = n.parent != nil || hasKids
        pick("连接线颜色",colors,wire?.color,enabled:hasWire,labels:names) { c in changeNodeWires { $0.color = c } }
        pick("连接线",WireFormat.kinds,wire?.kind,enabled:hasWire) { v in changeNodeWires { $0.kind = v } }
        menu.addItem(.separator())
        pick("图标",["★","✓","?","!","①","②","③","◆",""],n.symbol,labels:["":"清除"]) { v in style { $0.symbol = v } }
        action("插入图片…",picture)
        if n.picture != nil { action("删除图片") { style { $0.picture = nil } } }
        action("备注…") { note = node.note; noteOpen = true }
        return menu
    }

    func changeNodeWires(_ transform:(inout WireFormat)->Void) {
        let ids = node.parent == nil ? tree.nodes.filter { $0.parent == selected }.map(\.id) : [selected]
        update { t in
            for id in ids {
                guard var f = t.format(id) else { continue }
                transform(&f); t.setWire(id,f)
            }
        }
    }
}
