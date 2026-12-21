import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct KongSlidesStartup: View {
    let session: EditorFileSession

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.06, green: 0.12, blue: 0.26),
                                    Color(red: 0.15, green: 0.34, blue: 0.78)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                Text("KongOffice")
                    .font(.system(size: 15, weight: .semibold))
                    .tracking(3)
                    .foregroundStyle(.white.opacity(0.78))
                Text("KongSlides").font(.system(size: 42, weight: .semibold))
                Text("课件编辑与课堂放映")
                    .font(.headline).foregroundStyle(.white.opacity(0.8))
                if session.opening,let page = session.progress.nativePage,let data = session.progress.preview {
                    NativeReadingPreview(data:data,page:page,previous:session.progress.previousSnapshot,width:300)
                    .onAppear { session.progress.nativeShownAt = session.progress.nativeShownAt ?? OpenTiming.now }
                    Button("取消打开") { session.cancelOpening() }.tint(.white)
                } else if let total = session.progress.total, session.opening {
                    if session.progress.draftID != nil { Button("编辑第 \(session.progress.draftPage) 页讲稿") { session.progress.editDraft() } }
                if let data = session.progress.preview { HomeCover(data: data).frame(width: 280, height: 158) }
                    ProgressView(value: Double(session.progress.completed), total: Double(total)) {
                        Text("\(session.progress.stage) PPTX · \(session.progress.completed) / \(total) 页")
                    }.frame(width: 240).tint(.white)
                    Button("取消打开") { session.cancelOpening() }.tint(.white)
                } else {
                    ProgressView(session.opening ? "正在读取课件…" : "正在启动")
                        .controlSize(.small).tint(.white).padding(.top, 6)
                    if session.opening { Button("取消打开") { session.cancelOpening() }.tint(.white) }
                }
            }
            .foregroundStyle(.white)
            .padding(40)
        }
        .accessibilityIdentifier("kongoffice-startup")
    }
}

struct KongSlidesHome: View {
    let session: EditorFileSession
    @State private var query = ""
    @State private var recovery = false
    @State private var selection: HomeFileSelection?

    private enum Place: Hashable { case home, recent, favorites, group(UUID) }
    @State private var place: Place = .home
    @State private var settings = false
    @AppStorage("studyHomeList") private var listMode = false
    @AppStorage("studyHomeSnapshots") private var showSnapshots = true
    @FocusState private var searchFocused: Bool
    private let ink = Color(red: 0.105, green: 0.16, blue: 0.27)
    private let red = Color(red: 0.62, green: 0.21, blue: 0.14)
    private func heading(_ size: CGFloat) -> Font { .custom("Songti SC", size: size).weight(.bold) }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var title: String {
        if !term.isEmpty { return "搜索结果" }
        switch place {
        case .home, .recent: return "最近打开"
        case .favorites: return "我的收藏"
        case .group(let id): return session.homeLibrary.groups.first { $0.id == id }?.name ?? "收藏分组"
        }
    }

    private var files: [URL] {
        if !term.isEmpty {
            var seen = Set<String>()
            return (session.recentURLs + session.favoriteURLs).filter { url in
                guard seen.insert(url.path).inserted else { return false }
                let item = session.homeLibrary.previews[url.path]
                return [url.lastPathComponent, item?.title ?? "", item?.section ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(term) }
            }
        }
        switch place {
        case .home, .recent: return session.recentURLs
        case .favorites: return session.favoriteURLs
        case .group(let id): return session.homeLibrary.favorites.filter { $0.group == id }.map(\.url)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                tools
                Divider()
                if session.opening { loading.padding(.horizontal, 22).padding(.vertical, 8) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if place == .home && term.isEmpty { banner }
                        library
                    }
                    .frame(maxWidth: 1480, alignment: .topLeading)
                    .padding(22).frame(maxWidth: .infinity)
                }
                .id(place)
            }
        }
        .foregroundStyle(ink).tint(ink)
        .background(Color(red: 0.995, green: 0.991, blue: 0.982))
        .environment(\.colorScheme, .light)
        .onChange(of: session.findRequest) { searchFocused = true }
        .sheet(isPresented: $settings) {
            VStack(alignment: .leading, spacing: 20) {
                Text("首页设置").font(heading(23))
                Toggle("显示课件快照", isOn: $showSnapshots)
                Toggle("用列表显示课件", isOn: $listMode)
                Divider()
                HStack {
                    Text("KongSlides " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("完成") { settings = false }.keyboardShortcut(.defaultAction)
                }
            }.padding(26).frame(width: 360)
        }
        .accessibilityIdentifier("kongslides-home")
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL,
                  ["ppt", "pptx", "kongslides"].contains(url.pathExtension.lowercased()) else { return false }
            session.open(url)
            return true
        }
        .sheet(item: $selection) { file in
            HomeFilePreview(url: file.url, cached: session.homeLibrary.previews[HomeLibrary.path(file.url)]) {
                session.open(file.url)
            }
        }
        .sheet(isPresented: $recovery) {
            RecoveryBrowser { original, name in
                var copy = original
                copy.importedTitle = name + "（恢复）"
                return session.replace(with: copy, markEdited: true)
            }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { session.error != nil }, set: { if !$0 { session.error = nil } }
        )) {
            Button("好", role: .cancel) { session.error = nil }
        } message: { Text(session.error ?? "") }
    }

    private func nav(_ label: String, _ icon: String, _ destination: Place) -> some View {
        Button {
            query = ""
            place = destination
            searchFocused = false
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 21)
                Text(label).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }.font(.system(size: 15, weight: place == destination ? .semibold : .regular))
                .padding(.horizontal, 13).frame(height: 42)
                .background(ink.opacity(place == destination && term.isEmpty ? 0.115 : 0), in: .rect(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "book.fill").font(.system(size: 21))
                    .foregroundStyle(Color(red: 0.98, green: 0.91, blue: 0.76))
                    .frame(width: 42, height: 42).background(ink, in: .rect(cornerRadius: 10))
                Text("KongSlides").font(.system(size: 25, weight: .bold, design: .serif)).lineLimit(1).minimumScaleFactor(0.8)
            }.padding(.horizontal, 10).padding(.top, 23).padding(.bottom, 24)
            nav("首页", "house", .home)
            nav("最近打开", "clock", .recent)
            nav("我的收藏", "star", .favorites)
            Divider().padding(12)
            HStack {
                Text("收藏分组").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: addGroup) { Image(systemName: "plus") }.buttonStyle(.plain).help("新建收藏分组")
            }.foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 7)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(session.homeLibrary.groups) { group in
                        nav(group.name, "folder", .group(group.id))
                            .dropDestination(for: String.self) { paths, _ in
                                guard let path = paths.first, session.homeLibrary.favorites.contains(where: { $0.path == path }) else { return false }
                                setGroup(group.id, for: URL(fileURLWithPath: path))
                                return true
                            }
                    }
                }
            }
            Divider().padding(.horizontal, 10)
            Button { _ = RecoverySession.shared.shouldOffer(); recovery = true } label: {
                Label("恢复课件", systemImage: "clock.arrow.circlepath")
            }.padding(.leading, 13).frame(height: 38).disabled(session.opening)
            Button { settings = true } label: { Label("设置", systemImage: "gearshape") }.padding(.leading, 13).frame(height: 38)
        }
        .buttonStyle(.plain).font(.system(size: 15))
        .padding(.horizontal, 12).padding(.bottom, 15).frame(width: 224)
        .background(Color(red: 0.957, green: 0.952, blue: 0.941))
    }

    private var tools: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                TextField("搜索课件", text: $query).textFieldStyle(.plain)
                    .focused($searchFocused).accessibilityIdentifier("kongslides-home-search")
                    .onExitCommand { query = ""; searchFocused = false }
                if query.isEmpty { Text("⌘F").font(.callout) }
                else { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
            }
            .font(.system(size: 15)).foregroundStyle(ink.opacity(0.78))
            .padding(.horizontal, 12).frame(minWidth: 170, maxWidth: 435, minHeight: 36)
            .background(ink.opacity(0.035), in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(ink.opacity(searchFocused ? 0.6 : 0.15)))
            Spacer(minLength: 0)
            if session.hasDocument {
                Button("继续编辑") { session.continueEditing() }.buttonStyle(.plain).disabled(session.opening)
            }
            Button { session.chooseFile() } label: {
                Label("打开课件", systemImage: "folder").padding(.horizontal, 14).frame(height: 36)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(ink.opacity(0.32)))
            }.buttonStyle(.plain).disabled(session.opening)
            Menu {
                Button("空白课件") { session.newDeck() }
                Divider()
                ForEach(TeachingTemplate.builtIns + TeachingTemplateStore.shared.items) { template in
                    Button(template.name) {
                        let deck = Deck(slides: [template.slide], images: template.images, canvas: template.canvas)
                        session.replace(with: deck, markEdited: true)
                    }
                }
            } label: {
                Label("新建课件", systemImage: "plus")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(width: 122, height: 36)
            .overlay {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                    Text("新建课件")
                    Image(systemName: "chevron.down").font(.caption)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(.white).background(ink, in: .rect(cornerRadius: 8))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }.disabled(session.opening)
            Menu {
                if session.hasDocument {
                    Button("放映前检查") { session.requestHomeAction(.preflight) }
                    Button("双屏排练并计时") { session.requestHomeAction(.rehearsal) }
                    Button("导出离线授课包…") { session.requestHomeAction(.classroomPackage) }
                    Divider()
                }
                Button("导出首页备份…", action: backupHome)
                Button("导入首页备份…", action: restoreHome)
                if let missing = session.favoriteURLs.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
                    Button("定位缺失收藏…") { locate(missing) }
                }
                Button("清除最近打开") { session.clearRecent() }.disabled(session.recentURLs.isEmpty)
            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 28) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(session.opening)
            .accessibilityLabel("更多课件操作")
        }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 22).frame(height: 65)
    }

    private var banner: some View {
        let path = session.homeLibrary.lastEdited
        let item = path.flatMap { session.homeLibrary.previews[$0] }
        let file = path.map { URL(fileURLWithPath: $0) }
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Color(red: 0.97, green: 0.95, blue: 0.91)
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle().fill(red).frame(width: 5)
                    ZStack {
                        ink
                        if showSnapshots, let data = item?.thumbnailPNG, let image = NSImage(data: data) {
                            Image(nsImage: image).resizable().scaledToFit()
                                .background(Color.white).clipShape(.rect(cornerRadius: 4))
                                .padding(22).accessibilityLabel("上次备课页面快照")
                        } else {
                            VStack(spacing: 12) {
                                Text(item == nil ? "KongOffice" : "上次停留页")
                                    .font(heading(16)).tracking(2)
                                Text(item.map { String($0.page) } ?? "KongSlides")
                                    .font(.system(size: item == nil ? 32 : 62, weight: .medium, design: .serif))
                                Rectangle().fill(Color.white.opacity(0.55)).frame(width: 52, height: 1)
                            }.foregroundStyle(.white)
                        }
                    }.frame(width: proxy.size.width * 0.39)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 9) {
                        Rectangle().frame(width: 27, height: 2)
                        Text(item == nil ? "KongOffice" : "上次备课").font(heading(17))
                    }.foregroundStyle(red)
                    if let file, let item {
                        Text(file.deletingPathExtension().lastPathComponent)
                            .font(heading(min(43, proxy.size.width * 0.043))).lineLimit(1).minimumScaleFactor(0.55)
                            .help(file.path)
                        Text(item.section.isEmpty ? item.title : item.section)
                            .font(.system(size: 20, weight: .medium)).lineLimit(1)
                        Text("上次停留在第 \(String(item.page)) 页，共 \(String(item.total)) 页").font(.system(size: 15))
                        if item.pendingRepairs > 0 || item.preflightPages != nil {
                            Text("导入待修复 \(item.pendingRepairs) 页" + (item.preflightPages.map { " · 上次检查 \($0) 页待核对" } ?? ""))
                                .font(.caption).foregroundStyle(red)
                        }
                        HStack(spacing: 22) {
                            Button { session.open(file) } label: {
                                HStack { Text("接着备课"); Image(systemName: "arrow.right") }
                                    .padding(.horizontal, 20).frame(height: 39)
                                    .foregroundStyle(.white).background(ink, in: .rect(cornerRadius: 8))
                            }
                            Button { session.open(file, presentAfterOpening: true) } label: {
                                Label("从此页放映", systemImage: "play.circle")
                            }
                        }.font(.system(size: 16, weight: .medium)).padding(.top, 6)
                    } else {
                        Text("KongSlides").font(.system(size: 44, weight: .bold, design: .serif))
                        Text("课件编辑与课堂放映").font(heading(21))
                        Text("将 PPTX 或 KongSlides 课件拖到此处打开").foregroundStyle(.secondary)
                        Button("打开课件…") { session.chooseFile() }
                            .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 8)
                    }
                }.buttonStyle(.plain).disabled(session.opening)
                    .frame(width: proxy.size.width * 0.535, alignment: .leading).padding(.leading, 32)
            }
        }.frame(height: 266).clipShape(.rect(cornerRadius: 10))
    }
    private func addGroup() {
        let alert = NSAlert()
        alert.messageText = "新建收藏分组"
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 245, height: 25))
        field.placeholderString = "课程名称"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = String(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty, !session.homeLibrary.groups.contains(where: { $0.name == name }) else { return }
        session.updateLibrary { $0.groups.append(.init(name: name)) }
    }

    private func locate(_ old: URL) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.kongSlides, .slidePowerPoint] + [UTType(filenameExtension: "ppt")].compactMap { $0 }
        panel.message = "请定位「" + old.lastPathComponent + "」的新位置。"
        panel.prompt = "更新位置"
        guard panel.runModal() == .OK, let new = panel.url else { return }
        session.updateLibrary { $0.relocate(HomeLibrary.path(old), to: new) }
    }

    private func backupHome() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "KongSlides-首页备份.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try JSONEncoder().encode(session.homeLibrary.portableBackup()).write(to: url, options: .atomic)
        } catch { session.error = error.localizedDescription }
    }

    private func restoreHome() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let info = try url.resourceValues(forKeys: [.fileSizeKey])
            guard let size = info.fileSize, size <= 8 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            let backup = try JSONDecoder().decode(HomeLibrary.self, from: Data(contentsOf: url))
            session.updateLibrary { $0.merge(backup.portableBackup()) }
        } catch { session.error = "无法导入首页备份。\n" + error.localizedDescription }
    }

    private var loading: some View {
        HStack {
            if let page = session.progress.nativePage,let data = session.progress.preview {
                NativeReadingPreview(data:data,page:page,previous:session.progress.previousSnapshot,width:180)
                    .onAppear { session.progress.nativeShownAt = session.progress.nativeShownAt ?? OpenTiming.now }
            } else if let total = session.progress.total, total > 0 {
                ProgressView(value: Double(session.progress.completed), total: Double(total))
                if session.progress.draftID != nil { Button("编辑第 \(session.progress.draftPage) 页讲稿") { session.progress.editDraft() } }
                if let data = session.progress.preview { HomeCover(data: data).frame(width: 160, height: 90) }
                Text("\(session.progress.stage) · \(session.progress.completed) / \(total) 页").monospacedDigit()
            } else {
                ProgressView().controlSize(.small)
                Text("正在打开课件…")
            }
            Spacer()
            Button("取消") { session.cancelOpening() }
        }
    }

    private var library: some View {
        let urls = files
        return VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(title).font(heading(27)).lineLimit(1)
                Spacer()
                Picker("视图", selection: $listMode) {
                    Image(systemName: "square.grid.2x2").tag(false).help("网格")
                    Image(systemName: "list.bullet").tag(true).help("列表")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 94)
            }
            if urls.isEmpty {
                ContentUnavailableView(term.isEmpty ? "暂无课件" : "没有匹配的课件",
                                       systemImage: term.isEmpty ? "rectangle.stack" : "magnifyingglass",
                                       description: Text(term.isEmpty ? "打开课件或从最近记录中添加收藏。" : "请尝试其他课程名或章节。"))
                    .frame(maxWidth: .infinity, minHeight: 175)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top),
                                         count: listMode ? 1 : 3), spacing: listMode ? 4 : 25) {
                    ForEach(urls, id: \.path) { url in
                        if session.isFavorite(url) {
                            fileCard(url, favorite: true)
                                .draggable(url.path)
                                .dropDestination(for: String.self) { values, _ in
                                    guard let path = values.first, place != .home, place != .recent, term.isEmpty,
                                          session.homeLibrary.favorites.contains(where: { $0.path == path }) else { return false }
                                    session.updateLibrary { $0.move(path, before: url.path) }
                                    return true
                                }
                        } else {
                            fileCard(url, favorite: false)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func cover(_ url: URL, item: HomeLibrary.Preview?) -> some View {
        Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit).overlay {
            if showSnapshots, let data = item?.coverPNG ?? item?.thumbnailPNG, let image = NSImage(data: data) {
                ZStack {
                    Color.white
                    Image(nsImage: image).resizable().scaledToFit()
                }
            } else {
                let palette = [ink, Color(red: 0.24, green: 0.34, blue: 0.32), Color(red: 0.57, green: 0.25, blue: 0.18)]
                let tone = palette[url.lastPathComponent.utf8.reduce(0) { $0 + Int($1) } % palette.count]
                ZStack(alignment: .leading) {
                    tone
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(heading(listMode ? 11 : 23)).lineLimit(2).minimumScaleFactor(0.63)
                        .foregroundStyle(.white).padding(listMode ? 6 : 17)
                }
            }
        }.clipShape(.rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(ink.opacity(0.12)))
    }

    private func shortDate(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        if calendar.isDateInToday(date) { return "今天 " + time }
        if calendar.isDateInYesterday(date) { return "昨天 " + time }
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) { return "\(month)月\(day)日" }
        return "\(calendar.component(.year, from: date))/\(month)/\(day)"
    }

    private func fileCard(_ url: URL, favorite: Bool) -> some View {
        let item = session.homeLibrary.previews[url.path]
        let name = url.deletingPathExtension().lastPathComponent
        let missing = !FileManager.default.fileExists(atPath: url.path)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let layout = listMode ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return layout {
            Button { if missing && favorite { locate(url) } else { session.open(url) } } label: {
                cover(url, item: item).frame(width: listMode ? 96 : nil)
            }.buttonStyle(.plain).help(url.path).accessibilityLabel("打开 " + name)
            HStack(alignment: .top, spacing: 7) {
                Button { selection = HomeFileSelection(url: url) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(name).font(.system(size: 16, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        if missing {
                            Text("文件位置已变").foregroundStyle(red)
                        } else {
                            Text([modified.map(shortDate),
                                  item.map { String($0.total) + " 页" }, listMode || item == nil ? url.pathExtension.uppercased() : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 12)).lineLimit(1).foregroundStyle(.secondary)
                        }
                        if listMode { Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help("预览 " + url.path)
                Button { session.toggleFavorite(url) } label: {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .foregroundStyle(favorite ? Color.orange : ink.opacity(0.75)).frame(width: 22, height: 22)
                }.buttonStyle(.plain).accessibilityLabel((favorite ? "移除收藏 " : "收藏 ") + name)
                Menu { fileActions(url, favorite: favorite, missing: missing) } label: {
                    Image(systemName: "ellipsis").frame(width: 20, height: 22)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多课件操作")
            }
        }.padding(.vertical, listMode ? 6 : 0).disabled(session.opening)
            .contextMenu { fileActions(url, favorite: favorite, missing: missing) }
    }

    @ViewBuilder private func fileActions(_ url: URL, favorite: Bool, missing: Bool) -> some View {
        Button("打开课件") { session.open(url) }.disabled(missing)
        Button("预览课件") { selection = HomeFileSelection(url: url) }.disabled(missing)
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.disabled(missing)
        if session.homeLibrary.recent.contains(url.path) {
            Button("从最近记录移除") { session.removeRecent(url) }
        }
        if favorite {
            Button("重新定位…") { locate(url) }
            Menu("移到分组") {
                Button("未分组") { setGroup(nil, for: url) }
                ForEach(session.homeLibrary.groups) { group in
                    Button(group.name) { setGroup(group.id, for: url) }
                }
            }
        }
        Button(favorite ? "移除收藏" : "添加收藏") { session.toggleFavorite(url) }
    }

    private func setGroup(_ group: UUID?, for url: URL) {
        session.updateLibrary { value in
            if let index = value.favorites.firstIndex(where: { $0.path == HomeLibrary.path(url) }) {
                value.favorites[index].group = group
            }
        }
    }

}

struct NativeReadingPreview:View {
    let data:Data
    let page:Int
    let previous:Bool
    let width:CGFloat
    var body:some View {
        ViewThatFits(in:.horizontal) {
            HStack {
                HomeCover(data:data).frame(width:width,height:width*9/16)
                status
            }
            VStack {
                HomeCover(data:data).frame(width:width,height:width*9/16)
                status
            }
        }
    }
    var status:some View {
        VStack(alignment:.leading,spacing:5) {
            Text(previous ? "上次预览 · 第 \(page) 页" : "当前预览 · 第 \(page) 页").font(.headline)
            HStack { ProgressView().controlSize(.small); Text("正在读取并校验课件…") }.font(.caption)
        }.fixedSize(horizontal:true,vertical:false)
    }
}
