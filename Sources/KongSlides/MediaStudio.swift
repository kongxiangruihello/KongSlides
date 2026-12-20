import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import CryptoKit

struct MediaStudio: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Deck
    @State private var selected: UUID?
    @State private var graphic = CourseGraphic()
    @State private var preview: NSImage?
    @State private var graphicError = ""
    @State private var message = ""
    @State private var tab = 0
    @State private var clip = ClipOptions()
    @State private var mask = "rect"
    @State private var ratio = 0
    @State private var busy = false
    @State private var formula = "x² + y² = r²"
    @State private var inventory = ""
    @State private var duration = 0.0
    let page: Int
    let commit: (Deck,UUID?) -> Void
    init(initial:Deck,page:Int,selected:UUID?,commit:@escaping (Deck,UUID?)->Void) {
        self.page = page; self.commit = commit
        _draft = State(initialValue:initial)
        _selected = State(initialValue:selected)
        let o = initial.slides[page].objects.first { $0.id == selected }
        _tab = State(initialValue:o?.graphicData != nil ? 0 : o?.movie != nil ? 2 : o?.kind == .image ? 1 : o?.kind == .table ? 3 : 0)
    }
    var slide:Slide { draft.slides[page] }
    var target:SlideObject? { slide.objects.first { $0.id == selected && !$0.isLocked && $0.decorationSource == nil } }
    func change(_ operation:(inout SlideObject)->Void) {
        guard let item = target, let i = slide.objects.firstIndex(where:{$0.id == item.id}) else { return }
        var value = item; operation(&value)
        draft.slides[page].objects[i] = value
        message = "已修改，点“完成”写入课件"
    }
    func place(_ asset:StudioAsset, name:String, replace:Bool, data:CourseGraphic? = nil, movie:SlideMovie? = nil) {
        let key = UUID()
        let canvas = draft.pageCanvas
        let size = NSImage(data:asset.png)?.size ?? CGSize(width:16,height:9)
        let factor = min(canvas.width*0.84/max(1,size.width),canvas.height*0.8/max(1,size.height))
        let w = max(1,size.width*factor), h = max(1,size.height*factor)
        var o = SlideObject(kind:.image,x:(canvas.width-w)/2,y:(canvas.height-h)/2,width:w,height:h,imageID:key,movie:movie)
        if replace, let old = target, old.kind == .image { o = old }
        o.imageID = key; o.vectorPDF = asset.pdf; o.objectName = name; o.graphicData = data
        draft.images[key] = asset.png
        if replace { change { $0 = o } }
        else { draft.slides[page].objects.append(o); selected = o.id }
        message = replace ? "已替换，保留原位置与尺寸" : "已插入，点“完成”写入课件"
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("媒体与学术图示").font(.title2.bold())
                Spacer()
                Menu(target?.label ?? "选择本页对象") {
                    ForEach(slide.objects.filter { !$0.isLocked && $0.decorationSource == nil }) { item in
                        Button(item.label) { selected = item.id; reload() }
                    }
                }.frame(width:240)
            }
            Picker("类别",selection:$tab) {
                ForEach(Array(["图表与图示","图片与 SVG","音频与视频","表格与公式","媒体检查"].enumerated()),id:\.offset) { i,t in Text(t).tag(i) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack(alignment:.top,spacing:18) {
                VStack(alignment:.leading,spacing:10) {
                    Text(tab == 0 ? "图示预览" : "第 \(page+1) 页").font(.headline)
                    if let preview {
                        Image(nsImage:preview).resizable().scaledToFit().frame(width:390,height:240)
                    } else { Text(graphicError).foregroundStyle(.secondary).frame(width:390,height:240) }
                    if tab == 0 {
                        Text("原生课件可再次编辑数据。导出 PPTX 使用图片，PDF 使用绘图内容。").font(.caption).foregroundStyle(.secondary)
                    } else if let item = target { Text(item.label).lineLimit(2) }
                    if busy { ProgressView().controlSize(.small) }
                }.frame(width:390)
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:13) {
                        switch tab {
                        case 0: charts
                        case 1: pictures
                        case 2: clips
                        case 3: tables
                        default: resources
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(4)
                }
            }
            Divider()
            HStack {
                Text(message).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    do { commit(try draft.validated(),selected); dismiss() }
                    catch { message = "文稿检查失败，请检查媒体和对象尺寸。" }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width:880,height:550)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear { reload(); refresh() }
        .onChange(of:graphic) { _,_ in refresh() }
        .onChange(of:tab) { _,_ in refresh() }
        .onChange(of:slide) { _,_ in refresh() }
        .onChange(of:selected) { _,_ in reload() }
        .task(id:target?.movie == nil ? nil : selected) {
            duration = 0
            guard let movie = target?.movie else { return }
            let value = await Task.detached(priority:.utility) { () -> Double in
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(movie.format.rawValue)
                defer { try? FileManager.default.removeItem(at:url) }
                do {
                    try movie.bytes.write(to:url)
                    let length = try await AVURLAsset(url:url).load(.duration)
                    return length.seconds.isFinite ? length.seconds : 0
                } catch { return 0 }
            }.value
            if !Task.isCancelled { duration = value }
        }
    }
    func refresh() {
        if tab == 0 {
            do { preview = NSImage(data:try graphic.asset().png); graphicError = "" }
            catch { preview = nil; graphicError = error.localizedDescription }
        } else {
            preview = ClassroomExport.image(slide,images:draft.images,canvas:draft.pageCanvas,longEdge:900).flatMap { NSImage(data:$0) }
        }
    }
    func reload() {
        if let data = target?.graphicData { graphic = data }
        mask = target?.presetShape ?? "rect"
        clip = target?.playbackOptions ?? ClipOptions()
        ratio = 0
    }
    @ViewBuilder var charts:some View {
        Picker("类型",selection:$graphic.kind) {
            ForEach(CourseGraphic.Kind.allCases,id:\.self) { kind in Text(kind.rawValue).tag(kind) }
        }.onChange(of:graphic.kind) { old,new in
            if graphic.source == old.sample { graphic.source = new.sample; graphic.title = new.rawValue }
        }
        TextField("图示标题",text:$graphic.title).textFieldStyle(.roundedBorder)
        Text(graphic.kind.hint).font(.callout)
        TextEditor(text:$graphic.source).font(.body.monospaced()).frame(height:155).border(Color.secondary.opacity(0.3))
        HStack {
            Button("填入示例") { graphic.source = graphic.kind.sample }
            Spacer()
            Button("更新所选图示") { saveGraphic(true) }.disabled(target?.graphicData == nil || preview == nil)
            Button("插入新图示") { saveGraphic(false) }.disabled(preview == nil)
        }
    }
    func saveGraphic(_ replace:Bool) {
        do { place(try graphic.asset(),name:graphic.title.isEmpty ? graphic.kind.rawValue : graphic.title,replace:replace,data:graphic) }
        catch { message = error.localizedDescription }
    }
    func choosePicture(_ replace:Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image,.svg]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { place(try StudioAsset.read(url),name:url.lastPathComponent,replace:replace) }
        catch { message = "无法读取图片。SVG 请使用不引用外部资源的静态文件。" }
    }
    @ViewBuilder var pictures:some View {
        Button("插入图片或 SVG…") { choosePicture(false) }
        Text("使用本地静态 SVG。导入后以 PDF 绘图和高清预览保存，不能逐个编辑 SVG 路径。").font(.caption).foregroundStyle(.secondary)
        Divider()
        Group {
            Button("替换所选图片…") { choosePicture(true) }
            Picker("裁剪形状",selection:$mask) {
                Text("矩形").tag("rect"); Text("圆角矩形").tag("roundRect"); Text("椭圆").tag("ellipse"); Text("菱形").tag("diamond")
            }
            Picker("比例",selection:$ratio) {
                Text("保持原框").tag(0); Text("1∶1").tag(1); Text("4∶3").tag(2); Text("16∶9").tag(3); Text("3∶4").tag(4)
            }
            Button("应用裁剪") {
                guard let key = target?.imageID, let bytes = draft.images[key], let image = SlideDrawing.picture(bytes) else { return }
                change { o in
                    o.presetShape = mask == "rect" ? nil : mask
                    if ratio > 0 {
                        let r = [1.0,1,4.0/3,16.0/9,0.75][ratio]
                        let mid = CGPoint(x:o.frame.midX,y:o.frame.midY)
                        o.width = max(1,min(o.width,o.height*r)); o.height = max(1,o.width/r)
                        o.x = mid.x-o.width/2; o.y = mid.y-o.height/2
                        o.pictureCrop = PictureCrop.filling(image:CGSize(width:image.width,height:image.height),frame:o.frame.size)
                    }
                }
            }
        }.disabled(target?.kind != .image || target?.movie != nil)
    }
    @ViewBuilder var clips:some View {
        HStack { Button("插入音频…") { chooseMedia(true) }; Button("插入视频…") { chooseMedia(false) } }
        Text("MP3、M4A、WAV、MP4、MOV、M4V。单个文件最多 1 GB。").font(.caption)
        Divider()
        if target?.movie != nil {
            Text(duration > 0 ? "总时长 " + MoviePlayback.clock(duration) : "正在读取或无法确认时长")
            HStack {
                Text("开始（秒）"); TextField("开始",value:$clip.start,format:.number)
                Text("结束（秒）"); TextField("结束",value:$clip.end,format:.number)
            }
            Text("结束填 0 表示播放至片尾。").font(.caption)
            Toggle("循环播放",isOn:$clip.loop)
            Toggle("进入本页自动播放",isOn:$clip.automatic)
            HStack {
                Button("应用播放设置") {
                    guard clip.valid, duration > 0, clip.start < duration, clip.end <= duration else { message = "请在媒体时长范围内设置起止时间"; return }
                    if clip.automatic {
                        var update = slide
                        for i in update.objects.indices { update.objects[i].playbackOptions?.automatic = false }
                        draft.slides[page] = update
                    }
                    change { $0.playbackOptions = clip }
                }
                Button("更换封面…") { choosePicture(true) }
            }
            Text("每页仅一个自动播放对象。剪辑为非破坏性设置，PPTX 包含完整媒体，不应用片段限制。").font(.caption).foregroundStyle(.secondary)
        } else { Text("请选择本页音频或视频，再设置起止时间。") }
    }
    func chooseMedia(_ audio:Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = (audio ? ["mp3","m4a","wav"] : ["mp4","mov","m4v"]).compactMap { UTType(filenameExtension:$0) }
        guard panel.runModal() == .OK, let url = panel.url, let format = SlideMovie.Format(rawValue:url.pathExtension.lowercased()), format.audio == audio else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                guard let count = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, SlideMovie.accepts(count) else { throw CocoaError(.fileReadTooLarge) }
                let asset = AVURLAsset(url:url)
                guard try await asset.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
                let poster:StudioAsset
                if audio {
                    poster = try StudioAsset.make(size:CGSize(width:500,height:110)) { cg,rect in
                        cg.setFillColor(Palette.color("224951").cgColor); cg.fill(rect)
                        let title = "♫   " + String(url.deletingPathExtension().lastPathComponent.prefix(16))
                        (title as NSString).draw(at:CGPoint(x:24,y:42),withAttributes:[.font:NSFont.systemFont(ofSize:22),.foregroundColor:NSColor.white])
                    }
                } else {
                    let generator = AVAssetImageGenerator(asset:asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width:1600,height:1600)
                    let (image,_) = try await generator.image(at:.zero)
                    guard let png = PhotoStorage.png(image) else { throw CocoaError(.fileReadCorruptFile) }
                    poster = StudioAsset(png:png)
                }
                let bytes = try await Task.detached { try LargeMedia.fileBacked(Data(contentsOf:url,options:.mappedIfSafe)) }.value
                place(poster,name:url.lastPathComponent,replace:false,movie:SlideMovie(format:format,bytes:bytes))
            } catch { message = error.localizedDescription }
        }
    }

    @ViewBuilder var tables:some View {
        Text("表格配色").font(.headline)
        HStack {
            ForEach(["285C64","8B4035","354D76","414141"],id:\.self) { hex in
                Button {
                    change { o in
                        guard var table = o.table else { return }
                        for i in table.cells.indices {
                            let row = table.cells[i].row
                            table.cells[i].fill = row == 0 ? hex : (row%2 == 0 ? "EAEFF1" : "FFFFFF")
                            table.cells[i].bold = row == 0
                            table.cells[i].color = row == 0 ? "FFFFFF" : "20333D"
                            if var runs = table.cells[i].runs {
                                for j in runs.indices { runs[j].color = table.cells[i].color; runs[j].bold = row == 0 }
                                table.cells[i].runs = runs
                            }
                        }
                        o.table = table
                    }
                } label: { RoundedRectangle(cornerRadius:4).fill(Color(nsColor:Palette.color(hex))).frame(width:52,height:24) }
            }
        }.disabled(target?.table == nil)
        Text("选择已有表格，设置表头与交替行底色。").font(.caption)
        Divider()
        Text("行内公式与符号").font(.headline)
        TextField("公式",text:$formula).textFieldStyle(.roundedBorder)
        LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:7)) {
            ForEach(["∑","∫","√","π","∞","≈","≠","≤","≥","×","÷","±","→","∈","α","β","Δ","θ","²","³","₀","₁","₂","₃","∴","∵","∂","∇"],id:\.self) { symbol in
                Button(symbol) { formula += symbol }
            }
        }
        Button("插入为可编辑文本") {
            let o = SlideCanvas.widescreen.fitting(SlideObject(x:100,y:200,width:760,height:100,text:formula,fontSize:32),into:draft.pageCanvas)
            draft.slides[page].objects.append(o); selected = o.id; message = "已插入公式文本"
        }.disabled(formula.isEmpty)
    }
    @ViewBuilder var resources:some View {
        Button("检查全稿媒体") {
            busy = true
            let snapshot = draft
            Task {
                let report = await Task.detached(priority:.utility) { Self.audit(snapshot) }.value
                inventory = report; busy = false
            }
        }
        Text("按内容识别重复媒体，列出页码、大小与缺失资源。检查不会删除素材。").font(.caption)
        Text(inventory).textSelection(.enabled).font(.callout.monospacedDigit())
    }
    nonisolated static func audit(_ deck:Deck) -> String {
        var seen = [String:Int](), lines = [String](), total = 0
        for (i,page) in deck.slides.enumerated() {
            for o in page.objects where o.kind == .image {
                guard let id = o.imageID, let image = deck.images[id] else { lines.append("第 \(i+1) 页 · 图片缺失"); continue }
                let bytes = o.movie?.bytes ?? o.vectorPDF ?? image
                let key = LargeMedia.digest(bytes)
                let size = ByteCountFormatter.string(fromByteCount:Int64(bytes.count),countStyle:.file)
                var line = "第 \(i+1) 页 · \(o.label) · \(size)"
                if let prior = seen[key] { line += " · 与第 \(prior) 页重复" }
                else { seen[key] = i+1; total += bytes.count }
                if image.isEmpty || bytes.isEmpty || CGImageSourceCreateWithData(image as CFData,nil) == nil { line += " · 文件或封面异常" }
                lines.append(line)
            }
            for note in page.importReport?.diagnostics ?? [] where note.detail.contains("外链") || note.detail.contains("外部") {
                lines.append("第 \(i+1) 页 · " + note.detail)
            }
        }
        return "不同主素材 \(seen.count) 份 · \(ByteCountFormatter.string(fromByteCount:Int64(total),countStyle:.file))\n\n" + lines.joined(separator:"\n")
    }
}
