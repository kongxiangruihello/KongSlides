import AppKit
import SwiftUI

@MainActor
final class EditorWindow: NSWindowController, NSWindowDelegate, NSMenuDelegate {
    let session = EditorFileSession()

    init() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.identifier = NSUserInterfaceItemIdentifier("KongSlidesEditor")
        window.isReleasedWhenClosed = false
        window.delegate = self
        session.editorWindow = window
        window.contentViewController = NSHostingController(rootView: EditorWindowContent(session: session))
        window.contentMinSize = NSSize(width: 1040, height: 660)
        window.setFrameAutosaveName("KongSlidesEditor")
        window.center()
        session.statusChanged = { [weak self] in self?.updateTitle() }
        updateTitle()
    }

    required init?(coder: NSCoder) { nil }

    func launch() {
        let showSplash = session.beginLaunch()
        showEditor()
        guard showSplash else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(620))
            session.finishLaunch()
        }
    }

    func showEditor() {
        showWindow(nil)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func open(_ url: URL, startup: Bool = false) {
        if startup { _ = session.beginLaunch() }
        showEditor()
        session.open(url)
    }

    private func updateTitle() {
        let editing = session.screen == .editor
        window?.title = editing ? "\(session.name) — KongSlides" : "KongSlides"
        window?.representedURL = editing ? session.fileURL : nil
        window?.isDocumentEdited = session.isEdited
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let identity = session.identity
        return session.confirmReplacement {
            Task { @MainActor [weak self, weak sender] in
                guard let self, let sender, session.identity == identity else { return }
                await session.requestSave(asCopy: false, in: sender)
                // Preserve changes made while a large document was being written.
                guard session.identity == identity, !session.isEdited, !session.opening,
                      !session.saving, sender.isVisible else { return }
                sender.performClose(nil)
            }
        }
    }

    func windowWillClose(_ notification: Notification) { session.resetAfterClose() }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { session.undoManager }

    @objc private func newDeck(_ sender: Any?) {
        showEditor()
        session.newDeck()
    }

    @objc private func chooseFile(_ sender: Any?) {
        showEditor()
        session.chooseFile()
    }

    @objc private func findInSlides(_ sender: NSMenuItem) {
        guard window?.isKeyWindow == true,
              window?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        guard session.screen == .editor || (session.screen == .home && sender.tag == 0) else { return }
        session.findDirection = sender.tag
        session.findRequest = UUID()
    }

    @objc private func jumpToPage(_ sender: Any?) {
        showEditor()
        guard session.hasDocument else { return }
        session.continueEditing()
        session.pageJumpRequest = UUID()
    }

    @objc private func cut(_ sender: Any?) {
        if let textEditor = window?.firstResponder as? NSTextView {
            textEditor.cut(sender)
        } else if session.screen == .editor {
            session.cutRequest = UUID()
        }
    }

    @objc private func copy(_ sender: Any?) {
        if let textEditor = window?.firstResponder as? NSTextView {
            textEditor.copy(sender)
        } else if session.screen == .editor {
            session.copyRequest = UUID()
        }
    }

    @objc private func paste(_ sender: Any?) {
        if let textEditor = window?.firstResponder as? NSTextView {
            textEditor.paste(sender)
        } else if session.screen == .editor {
            session.pasteRequest = UUID()
        }
    }

    @objc private func pastePlain(_ sender: Any?) {
        if let textEditor = window?.firstResponder as? NSTextView {
            textEditor.pasteAsPlainText(sender)
        } else if session.screen == .editor {
            session.pastePlainRequest = UUID()
        }
    }

    @objc private func findAndReplace(_ sender: Any?) {
        guard window?.isKeyWindow == true,
              window?.attachedSheet == nil, NSApp.modalWindow == nil,
              session.screen == .editor else { return }
        session.findReplaceRequest = UUID()
    }

    @objc private func applyTextFormat(_ item: NSMenuItem) {
        guard window?.isKeyWindow == true, window?.attachedSheet == nil, NSApp.modalWindow == nil,
              session.screen == .editor,
              let action = item.representedObject as? EditorFileSession.TextFormatAction else { return }
        session.textFormatRequest = .init(action: action)
    }

    @objc private func save(_ sender: Any?) { requestSave(asCopy: false) }
    @objc private func saveAs(_ sender: Any?) { requestSave(asCopy: true) }
    @objc private func saveOriginalPowerPoint(_ sender: Any?) {
        guard let window else { return }
        Task { await session.saveBackToPowerPoint(in: window) }
    }

    @objc private func savePowerPointCopy(_ sender: Any?) { requestSave(asCopy: true, format: .powerPoint) }

    private func requestSave(asCopy: Bool, format: DeckSaveFormat? = nil) {
        guard let window else { return }
        Task { await session.requestSave(asCopy: asCopy, in: window, format: format) }
    }
    @objc private func openRecent(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { open(url) }
    }

    @objc private func clearRecent(_ sender: Any?) { session.clearRecent() }

    @objc private func showHome(_ sender: Any?) {
        showEditor()
        session.showHome()
    }
    @objc private func undo(_ sender: Any?) { currentUndoManager.undo() }
    @objc private func redo(_ sender: Any?) { currentUndoManager.redo() }

    private var currentUndoManager: UndoManager {
        (window?.firstResponder as? NSTextView)?.undoManager ?? session.undoManager
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        Task { await SoftwareUpdate.shared.check(manual: true) }
    }

    @objc private func toggleUpdates(_ item: NSMenuItem) {
        let enabled = item.state != .on
        UserDefaults.standard.set(enabled, forKey: SoftwareUpdate.automaticKey)
        item.state = enabled ? .on : .off
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = session.recentURLs
        if urls.isEmpty {
            let empty = NSMenuItem(title: "没有最近使用的课件", action: nil, keyEquivalent: "")
            menu.addItem(empty)
        }
        for url in urls {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            menu.addItem(item)
        }
        if !urls.isEmpty {
            menu.addItem(.separator())
            let clear = NSMenuItem(title: "清除菜单", action: #selector(clearRecent(_:)), keyEquivalent: "")
            clear.target = self
            menu.addItem(clear)
        }
    }

    func installMenus() {
        let menu = NSMenu()
        func addMenu(_ title: String) -> NSMenu {
            let entry = NSMenuItem()
            let submenu = NSMenu(title: title)
            entry.submenu = submenu
            menu.addItem(entry)
            return submenu
        }

        @discardableResult
        func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                  target: AnyObject? = nil, modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            item.keyEquivalentModifierMask = modifiers
            menu.addItem(item)
            return item
        }

        func formatItem(_ menu: NSMenu, _ title: String, _ action: EditorFileSession.TextFormatAction,
                        _ key: String = "", modifiers: NSEvent.ModifierFlags = .command) {
            let entry = item(menu, title, #selector(applyTextFormat(_:)), key, target: self, modifiers: modifiers)
            entry.representedObject = action
        }

        let application = addMenu("KongSlides")
        item(application, "关于 KongSlides", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        item(application, "检查更新…", #selector(checkForUpdates(_:)), target: self)
        let automatic = item(application, "自动检查更新", #selector(toggleUpdates(_:)), target: self)
        automatic.state = (UserDefaults.standard.object(forKey: SoftwareUpdate.automaticKey) as? Bool ?? true) ? .on : .off
        application.addItem(.separator())
        item(application, "隐藏 KongSlides", #selector(NSApplication.hide(_:)), "h")
        application.addItem(.separator())
        item(application, "退出 KongSlides", #selector(NSApplication.terminate(_:)), "q")

        let file = addMenu("文件")
        item(file, "新建课件", #selector(newDeck(_:)), "n", target: self)
        item(file, "打开…", #selector(chooseFile(_:)), "o", target: self)
        let recent = NSMenuItem(title: "最近使用", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: "最近使用")
        recent.submenu?.delegate = self
        file.addItem(recent)
        file.addItem(.separator())
        item(file, "关闭窗口", #selector(NSWindow.performClose(_:)), "w")
        item(file, "保存", #selector(save(_:)), "s", target: self)
        item(file, "另存为…", #selector(saveAs(_:)), "s", target: self, modifiers: [.command, .shift])
        item(file, "保存回原 PPTX…", #selector(saveOriginalPowerPoint(_:)), target: self)
        item(file, "另存为 PPTX…", #selector(savePowerPointCopy(_:)), target: self)

        let edit = addMenu("编辑")
        item(edit, "撤销", #selector(undo(_:)), "z", target: self)
        item(edit, "重做", #selector(redo(_:)), "z", target: self, modifiers: [.command, .shift])
        edit.addItem(.separator())
        item(edit, "剪切", #selector(cut(_:)), "x", target: self)
        item(edit, "复制", #selector(copy(_:)), "c", target: self)
        item(edit, "粘贴", #selector(paste(_:)), "v", target: self)
        item(edit, "粘贴并匹配样式", #selector(pastePlain(_:)), "v", target: self, modifiers: [.command, .option, .shift])
        item(edit, "全选", #selector(NSText.selectAll(_:)), "a")

        edit.addItem(.separator())
        item(edit, "查找整个课件…", #selector(findInSlides(_:)), "f", target: self)
        item(edit, "查找与替换…", #selector(findAndReplace(_:)), "f", target: self, modifiers: [.command, .option])
        item(edit, "查找下一页", #selector(findInSlides(_:)), "g", target: self)
        edit.items.last?.tag = 1
        item(edit, "查找上一页", #selector(findInSlides(_:)), "g", target: self, modifiers: [.command, .shift])
        edit.items.last?.tag = -1

        let format = addMenu("格式")
        formatItem(format, "粗体", .bold, "b")
        formatItem(format, "斜体", .italic, "i")
        formatItem(format, "下划线", .underline, "u")
        formatItem(format, "删除线", .strikethrough, "x", modifiers: [.command, .shift])
        formatItem(format, "上标", .superscript, "=", modifiers: [.command, .control])
        formatItem(format, "下标", .subscriptText, "-", modifiers: [.command, .control])
        format.addItem(.separator())
        formatItem(format, "增大字号", .largerSize, ".", modifiers: [.command, .shift])
        formatItem(format, "减小字号", .smallerSize, ",", modifiers: [.command, .shift])
        formatItem(format, "清除文字格式", .clearFormatting, "\\")
        format.addItem(.separator())
        formatItem(format, "项目符号", .bulletList, "8", modifiers: [.command, .shift])
        formatItem(format, "编号列表", .numberedList, "7", modifiers: [.command, .shift])
        formatItem(format, "增加缩进", .increaseIndent, "]", modifiers: [.command, .option])
        formatItem(format, "减少缩进", .decreaseIndent, "[", modifiers: [.command, .option])
        format.addItem(.separator())
        formatItem(format, "左对齐", .alignLeft, "l", modifiers: [.command, .shift])
        formatItem(format, "居中", .alignCenter, "e", modifiers: [.command, .shift])
        formatItem(format, "右对齐", .alignRight, "r", modifiers: [.command, .shift])
        formatItem(format, "两端对齐", .alignJustified, "j", modifiers: [.command, .shift])
        format.addItem(.separator())
        formatItem(format, "顶端对齐", .alignTop)
        formatItem(format, "垂直居中", .alignMiddle)
        formatItem(format, "底端对齐", .alignBottom)
        format.addItem(.separator())
        formatItem(format, "复制文字格式", .copyFormat, "c", modifiers: [.command, .option])
        formatItem(format, "粘贴文字格式", .pasteFormat, "v", modifiers: [.command, .option])
        format.addItem(.separator())
        formatItem(format, "框高随文字自动撑开", .autoFitGrow)
        formatItem(format, "溢出时自动缩小字号", .autoFitShrink)
        formatItem(format, "固定文本框尺寸", .autoFitNone)
        formatItem(format, "自适应文字高度", .autoFitHeight)

        let navigation = addMenu("导航")
        item(navigation, "返回首页", #selector(showHome(_:)), "1", target: self,
             modifiers: [.command, .shift])
        item(navigation, "前往幻灯片…", #selector(jumpToPage(_:)), "j", target: self)

        let window = addMenu("窗口")
        item(window, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(window, "缩放", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = window
        NSApp.mainMenu = menu
    }
}

private struct EditorWindowContent: View {
    let session: EditorFileSession

    var body: some View {
        let identity = session.identity
        let snapshot = session.document
        let document = Binding(
            get: { session.identity == identity ? session.document : snapshot },
            set: { if session.identity == identity { session.edit($0) } }
        )
        ZStack {
            if session.hasDocument {
                let editing = session.screen == .editor
                EditorView(document: document, session: session, documentIdentity: identity)
                    .id(identity)
                    .opacity(editing ? 1 : 0)
                    .allowsHitTesting(editing)
                    .accessibilityHidden(!editing)
            }
            switch session.screen {
            case .splash: KongSlidesStartup(session: session)
            case .home: KongSlidesHome(session: session)
            case .editor: EmptyView()
            }
            if session.opening, let data = session.progress.preview, let total = session.progress.total {
                VStack(spacing:16) {
                    HStack {
                        Text("第 \(session.progress.draftPage) 页 · 预览").font(.headline)
                        Spacer()
                        Text("正在载入全文  \(session.progress.completed) / \(total)").monospacedDigit()
                        Button("编辑本页讲稿") { session.progress.editDraft() }
                        Button("取消打开") { session.cancelOpening() }
                    }
                    ProgressView(value:Double(session.progress.completed),total:Double(total))
                    HomeCover(data:data).frame(maxWidth:.infinity,maxHeight:.infinity)
                        .onAppear { session.progress.previewAt = OpenTiming.now }
                }
                .padding(24).background(Color(nsColor:.windowBackgroundColor))
            }
        }
        .frame(minWidth: 1040, minHeight: 660)
        .tint(Color(nsColor: Palette.color(Palette.indigo)))
    }
}
