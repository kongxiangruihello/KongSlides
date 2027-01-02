import AVFoundation
import AppKit
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

@main
struct KongSlidesApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let lifecycle = AppLifecycle()
        application.delegate = lifecycle
        application.setActivationPolicy(.regular)
        withExtendedLifetime(lifecycle) { application.run() }
    }
}

struct SlideSurface: View {
    let slide: Slide
    let images: [UUID: Data]
    var omittedObject: UUID? = nil
    var omittedTableCell: String? = nil
    var omitTextOnly = false
    var hiddenObjects: Set<UUID> = []
    var canvas: SlideCanvas = .widescreen
    var imageCache: SlideImageCache? = nil
    var thumbnail = false
    var motion: [UUID:Double] = [:]
    var minds:[UUID:MindScene] = [:]
    var didDraw: ((Double, Double) -> Void)? = nil

    var body: some View {
        Canvas(rendersAsynchronously: thumbnail) { graphics, size in
            guard size.width > 0, size.height > 0 else { return }
            var imageTime = 0.0
            graphics.withCGContext { context in
                var visible = slide
                if omitTextOnly, let omittedObject,
                   let idx = visible.objects.firstIndex(where: { $0.id == omittedObject }) {
                    switch visible.objects[idx].kind {
                    case .rectangle:
                        visible.objects[idx].hasShapeText = nil
                    case .table:
                        if let cellID = omittedTableCell,
                           var table = visible.objects[idx].table,
                           let cIdx = table.cells.firstIndex(where: { $0.id == cellID }) {
                            table.cells[cIdx].text = ""
                            table.cells[cIdx].runs = nil
                            visible.objects[idx].table = table
                        }
                    default:
                        visible.objects.remove(at: idx)
                    }
                    visible.objects.removeAll { hiddenObjects.contains($0.id) }
                } else {
                    visible.objects.removeAll { $0.id == omittedObject || hiddenObjects.contains($0.id) }
                }
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: size.width / canvas.width, y: -size.height / canvas.height)
                SlideDrawing.draw(visible, images: images, in: context, canvas: canvas, motion: motion, minds:minds,
                                  cachedPicture: imageCache.map { cache in
                    { data, id in
                        let start = OpenTiming.now
                        let image = cache.picture(data, id: id, thumbnail: thumbnail)
                        imageTime += OpenTiming.now - start
                        return image
                    }
                })
            }
            if let didDraw { didDraw(OpenTiming.now, imageTime) }
        }
        .aspectRatio(canvas.width / canvas.height, contentMode: .fit)
        .accessibilityLabel(slide.title)
    }
}

private struct ActiveObjectDrag: Equatable {
    var primaryID: UUID
    var movingIDs: Set<UUID>
    var delta: CGSize
    var duplicating = false
}

private final class CanvasPointerBox {
    var point: CGPoint?
}

struct EditorView: View {
    @Binding var document: SlidesDocument
    let session: EditorFileSession
    let documentIdentity: UUID
    @State private var slideID: UUID?
    @State private var imageCache = SlideImageCache()
    @State private var directory = SlideDirectory()
    @State private var showOpenTiming = false
    @State private var classroomSheet: ClassroomToolSheet?
    @State private var exportReceipt: ExportReceipt?
    @State private var detailedReceipt: ExportReceipt?
    @State private var exportBusy = false
    @State private var slideFilter = ClassroomSlideFilter.all
    @State private var workspaceLayout = ClassroomWorkspaceLayout.full
    @State private var styleBrush: SlideTextRun?
    @State private var styleBrushLocked = false
    @State private var zoomPercent: Double?
    @State private var locatedObject: UUID?
    @State private var locateTask: Task<Void, Never>?
    @State private var sidebarVisibleChapter: UUID?
    @State private var sidebarCards = SidebarCards()
    @State private var hiddenObjects: Set<UUID> = []
    @State private var renameTarget: SlideObject?
    @State private var objectName = ""
    @AppStorage("snapCanvasObjects") private var snapEnabled = true
    @State private var canvasSnap: CanvasSnap?
    @State private var activeDrag: ActiveObjectDrag?
    @State private var activeTransform: ActiveObjectTransform?
    @State private var duplicateMemory: SmartDuplicateMemory?
    @State private var canvasPointer = CanvasPointerBox()
    @State private var selectedTableCells: Set<String> = []
    @State private var tableCellAnchor: String?
    @State private var spaceHeld = false
    @State private var canvasPan: CGSize = .zero
    @State private var pageDragSession = SidebarDragSession()
    @State private var selectedPageIDs: Set<UUID> = []
    @State private var pageSelectionAnchor: UUID?
    @State private var pageToReveal: UUID?
    @State private var visitHistory = SlideVisitHistory()
    @State private var pageJumpSheet = false
    @State private var overviewSheet = false
    @State private var citationSheet = false
    @State private var rehearsalSheet = false
    @State private var rehearsedChapters: [ChapterRehearsal] = []
    @State private var pendingJump: Int?
    @State private var collapsedSections: Set<UUID> = []
    @State private var pageCommands = false
    @State private var pendingDeletion: Set<UUID> = []
    @State private var notesFocus = false
    @State private var teachingSheet: TeachingSheet?
    @State private var canvasSheet = false
    @State private var effectsSheet = false
    @State private var cropTarget:SlideObject?
    @State private var inlineGraphic: GraphicRequest?
    @State private var liveGraphic: GraphicCanvasDraft?
    @State private var graphicRequest: GraphicRequest?
    @State private var mediaSheet = false
    @State private var academicSheet = false
    @AppStorage("academic.grid") private var academicGrid = false
    @AppStorage("academic.step") private var academicStep = 20.0
    @State private var fontReplacementSheet = false
    @State private var formatText: SlideObject?
    @State private var editTable: SlideObject?
    @State private var recoverySheet = false
    @State private var recoveryID = UUID()
    @State private var recoveryPending: Task<Void, Never>?
    @State private var referencePDF: ReferenceFile?
    @State private var savedSnapshot: DeckSnapshot?
    @ObservedObject private var templateStore = TeachingTemplateStore.shared
    @AppStorage("speakerNotesFontSize") private var notesFontSize = 16.0
    @State private var notesHeight = 108.0
    @GestureState private var notesResize = 0.0
    @State private var objectID: UUID?
    @State private var additionalObjects = Set<UUID>()
    @GestureState private var objectMarquee: CGRect?
    @State private var editingID: UUID?
    @State private var editingTableCellID: String?
    @State private var miniToolbarRect: CGRect?
    @State private var selectedTextRanges: [Range<Int>] = []
    @State private var selectNewText = false
    @State private var initialEditPoint: CGPoint?
    @State private var initialEditSelection: Range<Int>?
    @State private var placeCaretAtEnd = false
    @State private var requestedCaretOffset: Int?
    @State private var requestedEditSelection: Range<Int>?
    @State private var typingStyleOverride: SlideTextRun?
    @State private var linkedError: String?
    @State private var reviewMode: SlideReviewMode?
    @State private var preflightRows: [SlideReviewRow] = []
    @State private var preflightPageCount = 0
    @State private var checkingPreflight = false
    @State private var loadingMovie = false
    @State private var importing = false
    @State private var importTask: Task<PowerPoint.ImportedDeck, Error>?
    @State private var importProgress = ImportProgress()
    @State private var powerPointPageImport: PowerPointPageImport?
    @AppStorage("showSpeakerNotes") private var showNotes = true
    @AppStorage("showLayoutInspector") private var showInspector = true
    @AppStorage("sidebarWidth") private var sidebarWidth = 206.0
    @AppStorage("inspectorWidth") private var inspectorWidth = 230.0
    @State private var sidebarDrag = 0.0
    @State private var inspectorDrag = 0.0
    @State private var search = ""
    @State private var finding = false
    @State private var showReplaceBar = false
    @State private var replaceInput = ""
    @State private var replaceFeedback: String?
    private var findInput: String {
        get { session.findText }
        nonmutating set { session.findText = newValue }
    }
    @State private var findPending = false
    @State private var queuedFind: (term: String, direction: Int)?
    @State private var savedFilter = ClassroomSlideFilter.all
    @FocusState private var findFocused: Bool
    @State private var previewPlayback = MoviePlayback()
    @State private var presenter = PresentationController()
    @State private var codeComposerSheet = false
    @State private var lastLectureInk: [UUID: [PresentationStroke]] = [:]
    @State private var inkExportSheet = false

    init(document: Binding<SlidesDocument>, session: EditorFileSession, documentIdentity: UUID) {
        _document = document
        self.session = session
        self.documentIdentity = documentIdentity
        let page = session.activePageID
        _slideID = State(initialValue: page)
        _selectedPageIDs = State(initialValue: page.map { [$0] } ?? [])
        _pageSelectionAnchor = State(initialValue: page)
    }

    private var deck: Deck { document.deck }
    private var index: Int { directory.position(slideID, in: deck.slides) ?? 0 }
    private var slide: Slide { deck.slides[index] }
    private var selectedPages: Set<UUID> { selectedPageIDs.filter { directory.position($0, in: deck.slides) != nil } }
    private var selectedObjects: Set<UUID> {
        let valid = Set(slide.objects.filter { !$0.isLocked }.map(\.id))
        return additionalObjects.union(objectID.map { [$0] } ?? []).intersection(valid)
    }
    private var selection: Int? { slide.objects.firstIndex { $0.id == objectID } }
    private var formattingObject: SlideObject? {
        guard selectedObjects.count == 1, let selection else { return nil }
        let object = slide.objects[selection]
        guard !object.isLocked else { return nil }
        switch object.kind {
        case .text:
            return object
        case .rectangle:
            return (editingID == object.id || object.hasShapeText == true) ? object.asTextRenderObject : nil
        case .table:
            if editingID == object.id, let cellID = editingTableCellID,
               let cell = object.table?.cells.first(where: { $0.id == cellID }) {
                var cellObj = cell.textObject
                cellObj.id = object.id
                return cellObj
            }
            return nil
        default:
            return nil
        }
    }
    private var activeTextRanges: [Range<Int>] {
        formattingObject.map { object in
            selectedTextRanges.filter { $0.upperBound <= object.text.utf16.count }
        } ?? []
    }

    var body: some View { editorAlerts }

    private var editorSurface: some View {
        VStack(spacing: 0) {
            if inlineGraphic?.newMind != true && inlineGraphic?.original?.kind != .mindMap {
            controls.disabled(inlineGraphic != nil || cropTarget != nil)
            Divider()
            HStack(spacing:0) {
                if let selection, slide.objects[selection].canDragCrop,selectedObjects.count == 1 {
                    Button { startCrop(slide.objects[selection]) } label: { Label("裁剪",systemImage:"crop") }
                        .help("拖动裁剪框调整图片范围").padding(.leading,12)
                        .accessibilityIdentifier("crop-page-picture")
                }
            EditorFormattingToolbar(
                object: formattingObject,
                ranges: activeTextRanges,
                typingStyle: editingID != nil ? typingStyleOverride : nil,
                insertTextBox: insertTextBox,
                update: formatSelectedText,
                formatCharacters: applyCharacterFormatting,
                stepSize: stepSelectedFontSize,
                clearStyle: clearSelectedTextFormatting,
                editingText: editingID != nil,
                paintReady: styleBrush != nil,
                paintLocked: styleBrushLocked,
                paint: useStyleBrush,
                insertShape: { preset, styleIndex in
                    addObject(SlideShapeCatalog.makeObject(preset: preset, styleIndex: styleIndex, canvas: deck.pageCanvas))
                },
                insertConnector: { startArrow, endArrow in
                    addConnector(startArrow: startArrow, endArrow: endArrow)
                },
                insertRoutedConnector: { startArrow, endArrow, routing in
                    addConnector(startArrow: startArrow, endArrow: endArrow, routing: routing)
                },
                openCodeComposer: {
                    codeComposerSheet = true
                },
                insertAcademicSymbol: { text, baseline in
                    insertSymbolOrExpression(text, baseline: baseline)
                }
            )
            }.disabled(inlineGraphic != nil || cropTarget != nil)
            }
            if importing || session.opening {
                let progress = session.opening ? session.progress : importProgress
                HStack {
                    if let number = progress.nativePage,let data = progress.preview {
                        NativeReadingPreview(data:data,page:number,previous:progress.previousSnapshot,width:150)
                            .onAppear { progress.nativeShownAt = progress.nativeShownAt ?? OpenTiming.now }
                    } else if let count = progress.total, count > 0 {
                        ProgressView(value: Double(progress.completed), total: Double(count))
                        if session.opening, progress.draftID != nil { Button("编辑第 \(progress.draftPage) 页讲稿") { progress.editDraft() } }
                        if let data = progress.preview { HomeCover(data: data).frame(width: 102, height: 58) }
                        Text("\(progress.stage) · \(progress.completed) / \(count) 页").monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                        Text("正在打开课件…")
                    }
                    Spacer()
                    Button("取消") {
                        if session.opening { session.cancelOpening() } else { importTask?.cancel() }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            Divider()
            if finding {
                documentFindBar
                if let hit = directory.hit(slide, search: search) {
                    HStack(spacing: 10) {
                        (Text("第 \(index + 1) 页 · " + hit.field + "　" + hit.before)
                            + Text(hit.match).bold().foregroundColor(.accentColor) + Text(hit.after))
                            .font(.callout).lineLimit(1)
                        if hit.objectID != nil {
                            Button("定位编辑") { jumpToSearchHit(hit) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("find-locate-edit")
                        }
                    }
                    .padding(.bottom, 6)
                }
                Divider()
            }
            if let target = cropTarget {
                cropWorkspace(target)
            } else if let request = inlineGraphic {
                graphicWorkspace(request)
            } else { editorPanels }
            Divider()
            editorStatusBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(EditorKeyMonitor(handle: handleShortcut, flagsChanged: { event in
            if event.modifierFlags.contains(.option) { canvasSnap = nil }
        }, spaceChanged: { held in
            spaceHeld = held
        }))
        .onChange(of: zoomPercent) { canvasPan = .zero }
        .onAppear {
            imageCache.preload(deck, positions: [index, index + 1, index - 1])
            if deck.slides.first?.id != slideID { pageToReveal = slideID }
            if deck.slides.count < 100 && deck.importedTitle != nil && deck.slides.contains(where: { $0.importReport != nil }) {
                reviewMode = .imported
            }
            if RecoverySession.shared.shouldOffer() { recoverySheet = true }
        }
        .onDisappear {
            previewPlayback.stop()
            presenter.stop()
            imageCache.clear()
            importTask?.cancel()
            recoveryPending?.cancel()
            pageDragSession.cancel()
            locateTask?.cancel()
            RecoverySession.shared.close(recoveryID)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !importing, !session.opening, !session.saving else { return false }
            if urls.count == 1, let url = urls.first, CanvasImageDropPlanner.isDeckFileURL(url) {
                session.open(url)
                return true
            }
            let center = CGPoint(x: deck.pageCanvas.width / 2, y: deck.pageCanvas.height / 2)
            return handleDroppedImageURLs(urls, at: center, allowReplace: false)
        }
        .onChange(of: session.findRequest) {
            guard session.screen == .editor else { return }
            if finding && session.findDirection != 0 { moveFind(session.findDirection) }
            else { openFind() }
        }
        .onChange(of: session.findReplaceRequest) {
            guard session.screen == .editor else { return }
            openFind(withReplace: true)
        }
        .onChange(of: session.pageJumpRequest) { pageJumpSheet = true }
        .onChange(of: session.pasteRequest) { if session.screen == .editor { _ = pasteSelection() } }
        .onChange(of: session.pastePlainRequest) {
            if session.screen == .editor { _ = pastePlainTextAsObject(.general) }
        }
        .onChange(of: session.cutRequest) {
            guard session.screen == .editor else { return }
            let pages = selectedPages.isEmpty ? [slide.id] : selectedPages
            _ = cutSelection(pages)
        }
        .onChange(of: session.copyRequest) {
            guard session.screen == .editor else { return }
            let pages = selectedPages.isEmpty ? [slide.id] : selectedPages
            _ = copySelection(pages)
        }
        .onChange(of: session.textFormatRequest) { _, request in
            if let request, session.screen == .editor { performTextFormat(request.action) }
        }
    }

    private var editorNavigation: some View {
        editorSurface
        .sheet(isPresented: $rehearsalSheet) {
            VStack(alignment: .leading, spacing: 10) {
                Text("章节排练记录").font(.headline)
                List(rehearsedChapters) { chapter in
                    HStack {
                        Text(chapter.title)
                        Spacer()
                        let seconds = Int(chapter.seconds)
                        Text("实际 \(seconds / 60) 分 \(seconds % 60) 秒")
                        if let minutes = chapter.plannedMinutes { Text("计划 \(minutes) 分").foregroundStyle(.secondary) }
                    }
                }
                Button("关闭") { rehearsalSheet = false }.keyboardShortcut(.cancelAction)
            }.padding(18).frame(width: 470, height: 320)
        }
        .sheet(isPresented: $citationSheet) {
            let page = slide.id
            SlideCitationView(citation: slide.citation ?? .init()) { updated in
                if let index = deck.slides.firstIndex(where: { $0.id == page }) {
                    document.deck.slides[index].citation = updated == .init() ? nil : updated
                }
            }
        }
        .sheet(isPresented: $showOpenTiming) {
            VStack(alignment: .leading, spacing: 12) {
                Text("课件打开耗时").font(.headline)
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        Text(session.openTiming?.report ?? "尚无打开记录。").textSelection(.enabled)
                        Divider()
                        TimelineView(.periodic(from:.now,by:1)) { _ in
                            VStack(alignment:.leading,spacing:3) {
                                Text("当前进程内存　"+(OpenTiming.footprint.map { "\($0/1048576) MiB" } ?? "未记录"))
                                Text("编辑器图片像素缓存　\(imageCache.rasterBytes/1048576) MiB")
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).monospacedDigit()
                }.frame(width:464,height:440)
                Button("关闭") { showOpenTiming = false }.keyboardShortcut(.cancelAction)
            }
            .padding(18).frame(minWidth: 440)
        }
        .sheet(isPresented: $overviewSheet) {
            SlideOverview(deck: deck, current: slide.id, imageCache: imageCache, open: { id in
                search = ""
                selectPages([id])
            }, reorder: reorderOverviewPages, setBackup: setBackup)
        }
        .sheet(isPresented: $pageJumpSheet, onDismiss: applyPageJump) {
            PageJumpView(currentPage: index + 1, pageCount: deck.slides.count) { pendingJump = $0 }
        }
        .sheet(isPresented: $codeComposerSheet) {
            CodeBlockComposerSheet(canvas: deck.pageCanvas) { object in
                addObject(object)
            }
        }
        .sheet(isPresented: $inkExportSheet) {
            let strokeCount = lastLectureInk.values.reduce(0) { $0 + $1.count }
            VStack(alignment: .leading, spacing: 12) {
                Text("课堂板书保留与导出").font(.title3.bold())
                Text("本次放映共在 \(lastLectureInk.count) 页幻灯片上留下了 \(strokeCount) 笔课堂板书。可导出为带板书的矢量 PDF 或高清图片供课后复习分发。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    Button("导出整份课件（含板书标注）PDF…") {
                        inkExportSheet = false
                        exportAnnotatedLecturePDF(onlyAnnotated: false)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("仅导出有板书的 \(lastLectureInk.count) 页 PDF…") {
                        inkExportSheet = false
                        exportAnnotatedLecturePDF(onlyAnnotated: true)
                    }
                    Button("导出带板书高清 PNG 文件夹…") {
                        inkExportSheet = false
                        exportDeckPNGFolder(slideIDs: nil, withInk: true)
                    }
                }
                HStack {
                    Button("清除本次板书缓存", role: .destructive) {
                        lastLectureInk.removeAll()
                        inkExportSheet = false
                    }
                    Spacer()
                    Button("稍后在导出菜单处理") { inkExportSheet = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .frame(width: 470)
        }
        .onChange(of: session.homeAction, initial: true) { _, request in
            guard session.identity == documentIdentity, let request else { return }
            session.homeAction = nil
            switch request.action {
            case .preflight: runPreflight()
            case .rehearsal: startRehearsal()
            case .classroomPackage: exportClassroomPackage()
            case .presentCurrent:
                Task { @MainActor in
                    await Task.yield()
                    guard session.identity == documentIdentity, session.screen == .editor else { return }
                    startClassroomShow(fromCurrent: true)
                }
            }
        }
        .sheet(isPresented: $notesFocus, onDismiss: { selectPages([slide.id]) }) {
            NotesFocusView(document: $document, slideID: $slideID, fontSize: $notesFontSize)
        }
        .onChange(of: deck) { _, latest in
            recoveryPending?.cancel()
            let id = recoveryID
            let name = session.name
            recoveryPending = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(1))
                    RecoverySession.shared.write(RecoverySnapshot(savedAt: Date(), name: name, deck: latest), id: id)
                } catch {}
            }
        }
    }

    private var editorDocuments: some View {
        editorNavigation
        .sheet(isPresented: $recoverySheet) {
            RecoveryBrowser { original, name in
                var copy = original
                copy.importedTitle = name + "（恢复）"
                return session.replace(with: copy, markEdited: true)
            }
        }
        .sheet(isPresented: $effectsSheet) {
            LectureStudio(page: slide, images: deck.images, canvas: deck.pageCanvas, selected: objectID) { value, all in
                var updated = deck
                guard let i = updated.slides.firstIndex(where: { $0.id == value.id }) else { return }
                updated.slides[i] = value
                if all { for j in updated.slides.indices { updated.slides[j].cut = value.cut } }
                document.deck = updated
            }
        }
        .sheet(item: $graphicRequest) { request in
            GraphicEditor(request: request) { graphic in
                let (updated,chosen) = try document.deck.applyingGraphic(graphic, to:request)
                document.deck = updated
                additionalObjects = []
                objectID = chosen
            }
        }
        .sheet(isPresented: $mediaSheet) {
            MediaStudio(initial: deck, page: index, selected: objectID) { updated, chosen in
                previewPlayback.stop()
                document.deck = updated
                additionalObjects = []
                objectID = chosen
            }
        }
        .sheet(isPresented: $academicSheet) {
            AcademicStudio(initial: deck, page: index, selection: selectedObjects, pages: selectedPages) { result in
                document.deck = result
                objectID = nil
                additionalObjects = []
            }
        }
        .sheet(isPresented: $canvasSheet) {
            CanvasSizeView(deck: deck, slideID: slide.id) { size in document.deck = deck.fitted(to: size) }
        }
        .sheet(isPresented: $fontReplacementSheet) {
            FontReplacementView(names: SlideFonts.requested(in: deck)) { source, replacement, currentOnly in
                var changed = deck
                if currentOnly {
                    var one = Deck(slides: [slide])
                    SlideFonts.replace(source, with: replacement, in: &one)
                    changed.slides[index] = one.slides[0]
                } else { SlideFonts.replace(source, with: replacement, in: &changed) }
                if changed != deck { document.deck = changed }
                if reviewMode == .preflight { runPreflight() }
            }
        }
        .sheet(item: $formatText) { object in
            TextRunFormatView(object: object) { runs in
                if let index = slide.objects.firstIndex(where: { $0.id == object.id }) {
                    document.deck.slides[self.index].objects[index].textRuns = runs.isEmpty ? nil : runs
                }
            }
        }
        .sheet(item: $editTable) { object in
            if let table = object.table {
                SlideTableEditor(table: table) { updated in
                    objectBinding(object.id, \.table, fallback: nil).wrappedValue = updated
                }
            }
        }
    }

    private var editorSheets: some View {
        editorDocuments
        .sheet(item: $savedSnapshot) { snapshot in
            DeckSnapshotView(snapshot: snapshot, current: deck) { selection, notesOnly in
                do {
                    var restored = deck
                    if notesOnly, let selection {
                        for index in restored.slides.indices where selection.contains(restored.slides[index].id) {
                            if let old = snapshot.deck.slides.first(where: { $0.id == restored.slides[index].id }) {
                                restored.slides[index].speakerNotes = old.speakerNotes
                            }
                        }
                    } else {
                        restored = try selection.map { try snapshot.restoring($0, into: deck) } ?? snapshot.deck
                    }
                    let current = restored.slides.first(where: { $0.id == slide.id }) ?? restored.slides.first
                    document.deck = restored
                    search = ""
                    if let current { selectPages([current.id]) }
                } catch { linkedError = error.localizedDescription }
            }
        }
        .sheet(item: $referencePDF) { reference in
            ReferencePDFView(url: reference.url, deck: deck, selectedSlide: reference.selectedSlide, replace: replaceWithReference)
        }
        .sheet(item: $teachingSheet) { sheet in
            switch sheet {
            case .outline:
                TeachingOutlineView(templates: TeachingTemplate.builtIns + templateStore.items.filter(\.canGenerate)) {
                    insert($0, at: index + 1, asObject: false)
                }
            case .templates:
                TeachingTemplateView(library: templateStore) { item in
                    var page = item.slide
                    page.section = slide.section
                    insert(SlideClipboard(slides: [page], images: item.images, canvas: item.canvas), at: index + 1, asObject: false)
                }
            }
        }
        .sheet(item: $classroomSheet) { classroomTool($0) }
        .sheet(item: $powerPointPageImport) { source in
            PowerPointPageImportView(source: source) { page in
                mergePowerPointPage(page, from: source)
            }
        }
        .sheet(item: $detailedReceipt) { receipt in
            ExportReceiptView(receipt: receipt) { page in
                if deck.slides.contains(where: { $0.id == page }) { selectPages([page]) }
            }
        }
        .onChange(of: session.exportReceipt?.id) {
            if let receipt = session.exportReceipt {
                session.exportReceipt = nil
                exportReceipt = receipt
            }
        }
    }

    private var editorAlerts: some View {
        editorSheets
        .alert("重命名对象", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("名称", text: $objectName)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let target = renameTarget {
                    let value = objectName.trimmingCharacters(in: .whitespacesAndNewlines)
                    objectBinding(target.id, \.objectName, fallback: nil).wrappedValue = value.isEmpty ? nil : value
                }
                renameTarget = nil
            }
        }
        .alert("删除 \(pendingDeletion.count) 页幻灯片？", isPresented: Binding(
            get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion = [] } }
        )) {
            Button("删除", role: .destructive) {
                deleteSlides(pendingDeletion)
                pendingDeletion = []
            }
            Button("取消", role: .cancel) { pendingDeletion = [] }
        } message: { Text("所选页面及其讲稿会一起移除。") }
        .onChange(of: slide.id) {
            session.breakTypingCoalescing()
            previewPlayback.stop()
            imageCache.preload(deck, positions: [index + 1, index - 1])
            session.rememberPage(slide.id, for: documentIdentity)
            if selection == nil { objectID = nil }
            additionalObjects.removeAll()
            editingID = nil
            editingTableCellID = nil
            miniToolbarRect = nil
            activeDrag = nil
            canvasSnap = nil
            locatedObject = nil
            updateSidebarVisibleChapter()
        }
        .onChange(of: objectID) {
            session.breakTypingCoalescing()
            if editingID != objectID {
                editingID = nil
                editingTableCellID = nil
                miniToolbarRect = nil
                selectedTextRanges = []
                typingStyleOverride = nil
            }
        }
        .onChange(of: editingID) {
            session.breakTypingCoalescing()
            typingStyleOverride = nil
            requestedCaretOffset = nil
            requestedEditSelection = nil
            miniToolbarRect = nil
            if editingID == nil {
                editingTableCellID = nil
                initialEditPoint = nil
                initialEditSelection = nil
                placeCaretAtEnd = false
            }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { session.screen == .editor && (linkedError != nil || session.error != nil) },
            set: { if !$0 { linkedError = nil; session.error = nil } }
        )) {
            Button("好", role: .cancel) { linkedError = nil; session.error = nil }
        } message: { Text(linkedError ?? session.error ?? "") }

    }

    private func startCrop(_ object:SlideObject) {
        guard object.canDragCrop, !importing, !session.opening, !session.saving,
              let id = object.imageID, deck.images[id] != nil else { return }
        previewPlayback.stop()
        chooseObject(object.id,extend:false)
        editingID = nil
        cropTarget = object
    }

    private func cropWorkspace(_ target:SlideObject) -> some View {
        PictureCropWorkspace(object:target,slide:slide,images:deck.images,canvas:deck.pageCanvas,
                             hidden:hiddenObjects,cache:imageCache,cancel:{ cropTarget = nil }) { result in
            cropTarget = nil
            guard let i = slide.objects.firstIndex(where:{$0.id == target.id}),slide.objects[i] == target else {
                linkedError = "图片已变动，本次裁剪未应用。"
                return
            }
            if result != target { document.deck.slides[index].objects[i] = result }
        }
        .id(target.id)
        .onChange(of:slide.id) { _,_ in cropTarget = nil }
    }

    private func closeGraphic() {
        inlineGraphic = nil
        liveGraphic = nil
    }

    @ViewBuilder private func graphicWorkspace(_ request:GraphicRequest) -> some View {
        if request.newMind || request.original?.kind == .mindMap {
            MindBoard(request:request,page:slide,images:deck.images,canvas:deck.pageCanvas,cancel:closeGraphic) { graphic in
                let (updated,chosen) = try document.deck.applyingGraphic(graphic,to:request)
                document.deck = updated
                additionalObjects = []
                objectID = chosen
                closeGraphic()
            }.id(request.id).onChange(of:slide.id) { _,_ in closeGraphic() }
        } else { standardGraphicWorkspace(request) }
    }
    private func standardGraphicWorkspace(_ request:GraphicRequest) -> some View {
        HStack(spacing:0) {
            workspace
            Divider()
            GraphicEditor(request:request,live:{ asset in
                liveGraphic = GraphicCanvasDraft(page:slide,images:deck.images,request:request,asset:asset)
            },cancel:closeGraphic) { graphic in
                let (updated,chosen) = try document.deck.applyingGraphic(graphic,to:request)
                document.deck = updated
                objectID = chosen
                closeGraphic()
            }.id(request.id)
        }.onChange(of:slide.id) { _,_ in closeGraphic() }
    }

    private var editorPanels: some View {
        GeometryReader { geometry in
            let widths = EditorPanelWidths(windowWidth: geometry.size.width, preferredLeft: sidebarWidth,
                                          preferredRight: showInspector && workspaceLayout == .full ? inspectorWidth : nil)
            HStack(spacing: 0) {
                if workspaceLayout == .full {
                    sidebar.frame(width: widths.width(.left, translation: sidebarDrag))
                    EditorPanelResizeHandle(title: "拖动调整缩略图栏宽度，双击恢复默认", identifier: "resize-slide-sidebar",
                                            translation: $sidebarDrag, resize: { offset in
                        let width = widths.width(.left, translation: offset)
                        if width != widths.left { sidebarWidth = width }
                    }, reset: { sidebarWidth = 206 })
                    .frame(width: EditorPanelWidths.dividerWidth)
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if sidebarDrag != 0 { panelWidthBadge(widths.width(.left, translation: sidebarDrag)) }
                    }
                    .zIndex(1)
                }
                VStack(spacing: 0) {
                    if workspaceLayout != .notes { workspace }
                    if workspaceLayout == .notes || (showNotes && workspaceLayout == .full) {
                        Divider()
                        notes
                    }
                    if workspaceLayout == .full, let reviewMode {
                        Divider()
                        reviewPanel(reviewMode)
                    }
                }
                if showInspector && workspaceLayout == .full {
                    EditorPanelResizeHandle(title: "拖动调整版面属性宽度，双击恢复默认", identifier: "resize-layout-inspector",
                                            translation: $inspectorDrag, resize: { offset in
                        let width = widths.width(.right, translation: offset)
                        if width != widths.right { inspectorWidth = width }
                    }, reset: { inspectorWidth = 230 })
                    .frame(width: EditorPanelWidths.dividerWidth)
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if inspectorDrag != 0 { panelWidthBadge(widths.width(.right, translation: inspectorDrag)) }
                    }
                    .zIndex(1)
                    inspector.frame(width: widths.width(.right, translation: inspectorDrag))
                }
            }
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            controlRow(overflowCount: 0)
            controlRow(overflowCount: 1)
            controlRow(overflowCount: 2)
            controlRow(overflowCount: 3)
            controlRow(overflowCount: 4)
            controlRow(overflowCount: 5)
            controlRow(overflowCount: 6)
            controlRow(overflowCount: 7)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private enum CommandItem: CaseIterable, Hashable {
        case newPage, photo, movie, table, graphics, mind, notes, inspector, importDeck, exportDeck, check, play
    }

    private func controlRow(overflowCount: Int) -> some View {
        let hidden = Set([CommandItem.check, .exportDeck, .importDeck, .inspector, .notes, .table, .movie].prefix(overflowCount))
        return HStack(spacing: 0) {
            HStack(spacing: 9) {
                Button { session.showHome() } label: { Image(systemName: "house") }
                    .help("返回首页").accessibilityLabel("返回首页")
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.on.rectangle").foregroundStyle(Color.accentColor)
                    Text("KongSlides").font(.headline)
                }
                Divider().frame(height: 21)
            }.fixedSize()
            ForEach(CommandItem.allCases.filter { !hidden.contains($0) && $0 != .play && $0 != .check }, id: \.self) { item in
                Spacer(minLength: 8)
                command(item).fixedSize()
            }
            Spacer(minLength: 8)
            Menu {
                if !hidden.isEmpty {
                    Section("常用工具") {
                        ForEach(CommandItem.allCases.filter { hidden.contains($0) }, id: \.self) { item in
                            command(item)
                        }
                    }
                }
                if let file = session.currentDocumentURL {
                    Button(session.isFavorite(file) ? "移除课件收藏" : "收藏此课件") {
                        session.toggleFavorite(file)
                    }
                }
                Section("编辑与排版") {
                    Button("查找与替换…") { classroomSheet = .replace }.keyboardShortcut("f", modifiers: [.command, .shift])
                    Button("批量调整所选页…") { classroomSheet = .batch }.disabled(selectedPages.isEmpty)
                    Button("自动页码与课程页脚…") { classroomSheet = .footer }
                    Button("自定义编辑工具栏…") { classroomSheet = .toolbar }
                    Menu("编辑布局") {
                        ForEach(ClassroomWorkspaceLayout.allCases) { mode in
                            Button(mode.rawValue) { workspaceLayout = mode }
                        }
                    }
                    Button("全文替换字体…") { fontReplacementSheet = true }
                }
                Section("课件检查与恢复") {
                    Button("长课件性能测量…") { classroomSheet = .benchmark }
                    Button("查看打开耗时…") { showOpenTiming = true }.disabled(session.openTiming == nil)
                    Button("查看 PPTX 导入报告") { reviewMode = .imported }
                        .disabled(!deck.slides.contains { $0.importReport != nil })
                    Button("对照原稿 PDF…", action: chooseReferencePDF)
                    Button("课件恢复…") { recoverySheet = true }
                    Button("保存命名快照…", action: saveDeckSnapshot)
                    Button("打开课件快照…", action: openDeckSnapshot)
                }
                Section("专业编辑") {
                    Button("媒体与学术图示…") { focusCanvas(); previewPlayback.stop(); mediaSheet = true }
                        .keyboardShortcut("g", modifiers: [.command,.option,.shift])
                    Button("母版、排版与绘图…") { focusCanvas(); academicSheet = true }
                        .keyboardShortcut("m", modifiers: [.command, .option, .shift])
                    Toggle("标尺与网格", isOn: $academicGrid)
                }
                Section("课堂与放映") {
                    Button("动画与转场…") { focusCanvas(); effectsSheet = true }
                    Button("自定义放映顺序…") { classroomSheet = .shows }
                    Button("课后回顾…") { classroomSheet = .review }.disabled(deck.classroomReview == nil)
                    Button("排练放映并计时…", action: startRehearsal)
                }
            } label: { Label("更多", systemImage: "ellipsis.circle") }
            .fixedSize()
            if !hidden.contains(.check) {
                Spacer(minLength: 8)
                command(.check).fixedSize()
            }
            Spacer(minLength: 8)
            command(.play).fixedSize()
        }
    }

    @ViewBuilder
    private func command(_ item: CommandItem) -> some View {
        switch item {
        case .newPage:
            Menu {
                Button("空白页") { addSlide(Slide()) }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("标题页") { addSlide(.titleSlide("新章节", subtitle: "输入副标题")) }
                Button("原文与解读") { addSlide(.readingSlide()) }
                Divider()
                Button("从提纲生成课件…") { teachingSheet = .outline }
                Button("从教学版式新建…") { teachingSheet = .templates }
                Button("保存当前页为版式…", action: saveCurrentTemplate)
            } label: { Label("新建页", systemImage: "plus.rectangle") }
            .fixedSize()
        case .photo:
            Button(action: addImage) { Label("图片", systemImage: "photo") }
        case .movie:
            Button(action: addVideo) { Label("视频", systemImage: "video") }
                .help("插入视频…")
                .accessibilityIdentifier("insert-video")
                .disabled(loadingMovie || importing || session.opening || session.saving)
        case .mind:
            Button {
                focusCanvas()
                previewPlayback.stop()
                var request = GraphicRequest(page:slide.id)
                request.newMind = true
                inlineGraphic = request
            } label: { Label("思维导图",systemImage:"point.3.connected.trianglepath.dotted") }
            .disabled(importing || session.opening || session.saving)
            .accessibilityIdentifier("insert-native-mind")
        case .graphics:
            Button {
                focusCanvas()
                previewPlayback.stop()
                graphicRequest = GraphicRequest(page:slide.id)
            } label: { Label("图表与图示",systemImage:"chart.bar.xaxis") }
            .help("插入图表与图示，双击已有图表可编辑数据")
            .accessibilityIdentifier("insert-graphic")
            .disabled(importing || session.opening || session.saving)
        case .table:
            Button {
                let table = SlideTable(columns: [1, 1, 1], rows: [1, 1, 1], cells: (0..<9).map {
                    SlideTable.Cell(row: $0 / 3, column: $0 % 3, bold: $0 < 3, fill: $0 < 3 ? "EDF2FC" : nil)
                })
                let object = SlideObject(kind: .table, x: 110, y: 135, width: 540, height: 168, table: table)
                addObject(object)
                editTable = object
            } label: { Label("表格", systemImage: "tablecells") }
        case .notes:
            Button {
                if workspaceLayout != .full { workspaceLayout = .full; showNotes = true }
                else { showNotes.toggle() }
            } label: { Label("讲稿", systemImage: showNotes ? "note.text.badge.minus" : "note.text") }
            .tint(notesPanelVisible ? .accentColor : .secondary)
            .buttonStyle(.bordered)
            .background(notesPanelVisible ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
            .accessibilityAddTraits(notesPanelVisible ? .isSelected : [])
            .help(notesPanelVisible ? "隐藏逐字讲稿" : "显示逐字讲稿")
            .accessibilityIdentifier("toggle-notes-panel")
        case .inspector:
            Button {
                if workspaceLayout != .full { workspaceLayout = .full; showInspector = true }
                else { showInspector.toggle() }
            } label: { Label("属性", systemImage: "sidebar.right") }
                .tint(inspectorPanelVisible ? .accentColor : .secondary)
                .buttonStyle(.bordered)
                .background(inspectorPanelVisible ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
                .accessibilityAddTraits(inspectorPanelVisible ? .isSelected : [])
                .fixedSize()
                .help(inspectorPanelVisible ? "隐藏右侧版面属性" : "显示右侧版面属性")
                .accessibilityLabel(inspectorPanelVisible ? "隐藏右侧版面属性" : "显示右侧版面属性")
                .accessibilityIdentifier("toggle-inspector-panel")
        case .importDeck:
            Menu {
                Button("打开课件（切换当前课件）…") { session.chooseFile() }
                Button("在当前页后插入 PPTX 页面…") { importPowerPoint(.afterCurrent) }
                Button("把 PPTX 对象贴到当前页…") { importPowerPoint(.mergeIntoCurrent) }
                Button("追加 PPTX 页面到末尾…") { importPowerPoint(.append) }
            } label: { Label("导入", systemImage: "square.and.arrow.down") }
            .fixedSize()
            .disabled(importing || session.opening || session.saving)
            .accessibilityIdentifier("import-menu")
        case .exportDeck:
            Menu {
                Button("可编辑 PPTX…") {
                    if let window = NSApp.keyWindow {
                        Task { await session.requestSave(asCopy: true, in: window, format: .powerPoint) }
                    }
                }
                Button("投影 PDF…", action: exportProjectionPDF)
                if !lastLectureInk.isEmpty {
                    Button("上次课堂板书 PDF（\(lastLectureInk.count) 页含板书）…") {
                        inkExportSheet = true
                    }
                }
                Divider()
                Button("教师讲稿…") { exportTeachingPDF(.teacher) }
                Menu("学生配布稿") {
                    Button("每页 1 张（大图 + 笔记线）…") { exportTeachingPDF(.studentOne) }
                    Button("每页 2 张…") { exportTeachingPDF(.studentTwo) }
                    Button("每页 3 张…") { exportTeachingPDF(.studentThree) }
                    Button("每页 4 张（2×2 网格）…") { exportTeachingPDF(.studentFour) }
                    Button("每页 6 张（3×2 网格）…") { exportTeachingPDF(.studentSix) }
                }
                Button("一键双出（学生版 + 教师讲稿 PDF）…") {
                    exportDualHandoutPDFs(studentFormat: .studentThree, includeBackups: false)
                }
                Divider()
                Menu("高清图片（2x PNG）") {
                    Button("导出当前页 PNG…") { exportCurrentSlidePNG() }
                    Button("导出所选 \(selectedPages.count) 页 PNG 文件夹…") {
                        exportDeckPNGFolder(slideIDs: selectedPages)
                    }.disabled(selectedPages.isEmpty)
                    Button("导出整份课件 PNG 文件夹…") {
                        exportDeckPNGFolder(slideIDs: nil)
                    }
                }
                Menu("导出所选 \(selectedPages.count) 页") {
                    Button("另存 PPTX…") { exportSelected(selectedPages, format: .powerPoint) }
                    Button("导出 PDF…") { exportSelected(selectedPages, format: .projection) }
                    Button("导出高清 PNG 文件夹…") { exportDeckPNGFolder(slideIDs: selectedPages) }
                }.disabled(selectedPages.isEmpty)
                Menu("授课资料包") {
                    Button("整份课件…") { exportClassroomPackage() }
                    Button("本章…", action: exportChapterPackage).disabled(slide.section.isEmpty)
                }
                Button("教室兼容 PPTX 副本…") { classroomSheet = .compatibility }
            } label: { Label("导出", systemImage: "square.and.arrow.up") }
            .fixedSize()
            .disabled(importing || session.opening || session.saving || exportBusy)
            .accessibilityIdentifier("export-menu")
        case .check:
            Button(action: runPreflight) { Label("放映前检查", systemImage: "checklist") }
                .disabled(checkingPreflight)
        case .play:
            Button { startClassroomShow() } label: { Label("放映", systemImage: "play.fill") }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: [.command, .option])
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("幻灯片").font(.headline)
                Spacer()
                Button { pageJumpSheet = true } label: {
                    Text("\(index + 1) / \(deck.slides.count)").monospacedDigit()
                }
                .buttonStyle(.borderless)
                .help("前往指定幻灯片（⌘J）")
                .contextMenu {
                    Button("返回上一浏览页（⌘[）") { stepVisitHistory(backward: true) }
                    Button("前进到下一浏览页（⌘]）") { stepVisitHistory(backward: false) }
                }
                .accessibilityLabel("前往指定幻灯片。当前第 \(index + 1) 页，共 \(deck.slides.count) 页")
                Button { stepEditorPage(-1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless).disabled(editorPage(-1) == nil)
                    .help("上一页（↑ 或 Page Up）").accessibilityLabel("上一页")
                Button { stepEditorPage(1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).disabled(editorPage(1) == nil)
                    .help("下一页（↓ 或 Page Down）").accessibilityLabel("下一页")
            }
            .padding(.horizontal, 12)
            Button(action: openFind) {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text("全文查找")
                    Spacer()
                    Text("⌘F").foregroundStyle(.secondary)
                }.padding(.horizontal, 10).frame(height: 32)
                .background(Color(nsColor: .textBackgroundColor), in: Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier("sidebar-search").padding(.horizontal, 12)
            Picker("筛选", selection: $slideFilter) {
                ForEach(ClassroomSlideFilter.allCases) { filter in Text(filter.rawValue).tag(filter) }
            }.disabled(finding).padding(.horizontal, 12)
            sidebarContext
            sidebarList
            Button { overviewSheet = true } label: { Label("网格总览…", systemImage: "square.grid.2x2") }
                .padding(.horizontal, 12).padding(.bottom, 8)
        }
        .padding(.top, 16)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func openFind() {
        openFind(withReplace: false)
    }

    private func openFind(withReplace: Bool) {
        if !finding {
            if slideFilter != .all || !collapsedSections.isEmpty { pageToReveal = slide.id }
            findInput = search
            savedFilter = slideFilter
            slideFilter = .all
            finding = true
        }
        if withReplace { showReplaceBar = true }
        replaceFeedback = nil
        findFocused = true
    }

    private func closeFind() {
        findFocused = false
        finding = false
        showReplaceBar = false
        replaceFeedback = nil
        queuedFind = nil
        findPending = false
        slideFilter = search.isEmpty && savedFilter.includes(slide) ? savedFilter : .all
        search = ""
        pageToReveal = slide.id
    }

    private func moveFind(_ direction: Int) {
        let term = findInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        if term != search {
            queuedFind = (term, direction)
            return
        }
        queuedFind = nil
        let matches = directory.matching(deck.slides, filter: .all, search: term)
        guard let target = directory.findTarget(in: matches, current: slide.id, direction: direction) else { return }
        activatePages(SidebarPageSelection(current: target, selected: [target], anchor: target),
                      reveal: true, keepFindFocus: findFocused)
    }

    private func jumpToSearchHit(_ hit: SlideSearchHit) {
        guard let targetID = hit.objectID,
              let targetObj = slide.objects.first(where: { $0.id == targetID }),
              !targetObj.isLocked else { return }
        findFocused = false
        chooseObject(targetID, extend: false)
        locateOnCanvas(targetObj)
        switch targetObj.kind {
        case .text:
            beginTextEditing(targetID, selectAll: false, clickPoint: nil, caretAtEnd: false, selection: hit.matchRange)
        case .rectangle:
            beginShapeTextEditing(targetID, clickPoint: nil, selection: hit.matchRange)
        case .table:
            if let cellID = hit.tableCellID {
                beginTableCellEditing(targetID, cellID: cellID, selectAll: false, clickPoint: nil, selection: hit.matchRange)
            }
        default:
            break
        }
    }

    private func performInlineReplace(currentSlideOnly: Bool, firstOnly: Bool = false) {
        let query = findInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        session.breakTypingCoalescing()
        var updated = deck
        let targetSlide: UUID? = currentSlideOnly ? slide.id : nil
        let currentHit = currentSlideOnly && firstOnly ? directory.hit(slide, search: query) : nil
        let summary = updated.replaceOccurrences(
            of: query,
            with: replaceInput,
            onSlide: targetSlide,
            firstOnly: firstOnly,
            targetObjectID: currentHit?.objectID,
            targetCellID: currentHit?.tableCellID
        )
        guard summary.count > 0 else {
            replaceFeedback = "未找到可替换项"
            return
        }
        document.deck = updated
        replaceFeedback = "已替换 \(summary.count) 处"
        let pages = updated.slides
        if let refreshed = try? SlideDirectory.scan(pages, term: query) {
            directory.install(refreshed, pages: pages, term: query)
            search = query
        }
        if let targetPage = summary.firstSlideID, targetPage != slide.id {
            selectPages([targetPage])
        }
        if firstOnly, summary.firstSlideID == slide.id,
           let objID = summary.firstObjectID,
           let obj = document.deck.slides[index].objects.first(where: { $0.id == objID }) {
            locateOnCanvas(obj)
        }
    }

    private var documentFindBar: some View {
        let matches = search.isEmpty ? [] : directory.matching(deck.slides, filter: .all, search: search)
        let position = matches.firstIndex { $0.id == slide.id }
        return VStack(spacing: 6) {
            HStack(spacing: 13) {
                Button(action: closeFind) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.system(size: 17))
                }.help("关闭查找（Esc）").accessibilityLabel("关闭查找")
                Text("查找").font(.headline)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索整个课件", text: Binding(get: { findInput }, set: { findInput = $0; replaceFeedback = nil }))
                        .textFieldStyle(.plain).focused($findFocused)
                        .accessibilityIdentifier("document-find")
                        .onSubmit { moveFind(1) }
                        .onExitCommand(perform: closeFind)
                        .onAppear { findFocused = true }
                        .task(id: findInput) {
                            let term = findInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !Task.isCancelled else { return }
                            if queuedFind?.term != term { queuedFind = nil }
                            findPending = !term.isEmpty && search != term
                            guard !term.isEmpty else { search = ""; return }
                            guard findPending else { return }
                            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                            let pages = deck.slides
                            let work = Task.detached(priority: .userInitiated) {
                                try SlideDirectory.scan(pages, term: term)
                            }
                            let result = await withTaskCancellationHandler {
                                try? await work.value
                            } onCancel: { work.cancel() }
                            guard !Task.isCancelled, finding, let result,
                                  findInput.trimmingCharacters(in: .whitespacesAndNewlines) == term else { return }
                            if pages == deck.slides { directory.install(result, pages: pages, term: term) }
                            search = term
                            findPending = false
                            moveFind(queuedFind?.term == term ? queuedFind?.direction ?? 0 : 0)
                        }
                    if !findInput.isEmpty {
                        Button { findInput = ""; search = ""; replaceFeedback = nil; findFocused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.accessibilityLabel("清空搜索")
                    }
                }
                .font(.system(size: 18)).padding(.horizontal, 14).frame(height: 40)
                .background(Color(nsColor: .textBackgroundColor), in: Capsule())
                .overlay(Capsule().strokeBorder(findFocused ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: findFocused ? 2.5 : 1))
                Text(findPending ? "查找中…" : search.isEmpty ? "" : matches.isEmpty ? "未找到" :
                     position.map { "匹配 \($0 + 1) / \(matches.count)" } ?? "共 \(matches.count) 页匹配")
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                HStack(spacing: 12) {
                    Button { moveFind(-1) } label: { Image(systemName: "chevron.left").frame(width: 26, height: 32) }
                        .help("上一匹配页（⇧⌘G）").accessibilityLabel("上一匹配页")
                    Button { moveFind(1) } label: { Image(systemName: "chevron.right").frame(width: 26, height: 32) }
                        .help("下一匹配页（⌘G）").accessibilityLabel("下一匹配页")
                }.font(.title3).disabled(findPending || matches.isEmpty)
                Button {
                    showReplaceBar.toggle()
                } label: {
                    Label("替换", systemImage: showReplaceBar ? "chevron.up" : "arrow.2.squarepath")
                        .font(.callout)
                }
                .help("展开或收起查找与替换（⌥⌘F）")
                .accessibilityIdentifier("toggle-find-replace")
                Divider().frame(height: 24)
                Menu {
                    Button(showReplaceBar ? "收起替换栏" : "展开替换栏（⌥⌘F）") { showReplaceBar.toggle() }
                    Button("高级批量替换面板…") { closeFind(); classroomSheet = .replace }
                    Button("关闭查找", action: closeFind)
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多查找选项")
            }
            if showReplaceBar {
                HStack(spacing: 10) {
                    Text("替换为").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    TextField("输入替换内容（留空则删除匹配词）", text: $replaceInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 280)
                        .accessibilityIdentifier("document-replace-input")
                        .onSubmit { performInlineReplace(currentSlideOnly: true, firstOnly: true) }
                    Button("替换此项") { performInlineReplace(currentSlideOnly: true, firstOnly: true) }
                        .buttonStyle(.bordered)
                        .disabled(findInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("替换当前页") { performInlineReplace(currentSlideOnly: true, firstOnly: false) }
                        .buttonStyle(.bordered)
                        .disabled(findInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("全部替换") { performInlineReplace(currentSlideOnly: false, firstOnly: false) }
                        .buttonStyle(.borderedProminent)
                        .disabled(findInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let replaceFeedback {
                        Text(replaceFeedback).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 30)
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: 860)
    }

    private var filteredSlides: [Slide] {
        // Find navigates the complete document. Only the explicit filter narrows the sidebar.
        directory.matching(deck.slides, filter: slideFilter, search: "")
    }

    private var visibleSlides: [Slide] {
        guard !finding, slideFilter == .all, !collapsedSections.isEmpty else { return filteredSlides }
        var sectionStart: Slide?
        return deck.slides.filter { row in
            if row.section != sectionStart?.section || sectionStart == nil { sectionStart = row }
            return row.id == sectionStart?.id || (sectionStart.map { !collapsedSections.contains($0.id) } ?? true)
        }
    }

    private func slideRow(_ row: Slide) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let position = directory.position(row.id, in: deck.slides) ?? 0
            if !row.section.isEmpty && (position == 0 || deck.slides[position - 1].section != row.section) {
                if search.isEmpty {
                    Button {
                        if collapsedSections.contains(row.id) { collapsedSections.remove(row.id) }
                        else { collapsedSections.insert(row.id) }
                        selectPages([row.id], reveal: !sidebarCards.reveal(row.id))
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: collapsedSections.contains(row.id) ? "chevron.right" : "chevron.down")
                            Text(row.section).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(sectionCount(row.id)).foregroundStyle(.secondary)
                        }
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 27)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityIdentifier("sidebar-section-" + row.id.uuidString)
                } else {
                    Text(row.section).font(.caption.weight(.semibold)).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            let isCurrent = row.id == slide.id
            let hit = directory.hit(row, search: search)
            let isSelected = isCurrent || selectedPageIDs.contains(row.id)
            Button { chooseSidebarPage(row.id) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    PageThumbnail(input: .init(row, in: deck), cache: imageCache)
                        .equatable()
                        .frame(maxHeight: 156)
                        .clipShape(.rect(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.24)))
                        .accessibilityHidden(true)
                    HStack(spacing: 7) {
                        Text(String(format: "%02d", position + 1)).monospacedDigit()
                            .fontWeight(row.id == slide.id ? .bold : .regular)
                            .foregroundStyle(row.id == slide.id ? Color.accentColor : Color.secondary)
                        if hit != nil {
                            Image(systemName: "magnifyingglass").foregroundStyle(Color.accentColor)
                                .accessibilityLabel("匹配页")
                        }
                        Text(row.title).lineLimit(1)
                        if row.isBackup {
                            Image(systemName: "eye.slash").foregroundStyle(.secondary)
                                .accessibilityLabel("备用页").help("备用页，顺序放映时跳过")
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.caption)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isSelected ? Color.accentColor.opacity(isCurrent ? 0.17 : 0.09) : .clear,
                            in: .rect(cornerRadius: 7))
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Color.accentColor.opacity(isCurrent ? 1 : 0.55), lineWidth: isCurrent ? 2 : 1)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("slide-thumbnail-" + row.id.uuidString)
            .background(SidebarCardPosition(id: row.id, cards: sidebarCards).allowsHitTesting(false))
            .modifier(SidebarRowDragModifier(
                enabled: canReorderRows,
                rowID: row.id,
                session: pageDragSession,
                onStart: { location in
                    beginSidebarRowDrag(row, position: position, at: location)
                }
            ))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            let pages = selectedPages.contains(row.id) ? selectedPages : [row.id]
            Button("所选 \(pages.count) 页另存为 PPTX…") { exportSelected(pages, format: .powerPoint) }
            Button("所选 \(pages.count) 页导出为 PDF…") { exportSelected(pages, format: .projection) }
            Menu("移到章节") {
                ForEach(chapterStarts) { chapter in
                    Button(chapter.section) { movePages(pages, to: chapter.id) }
                }
            }.disabled(chapterStarts.isEmpty)
            Divider()
            if pages.count > 1 {
                Button("复制所选 \(pages.count) 页") { duplicateSlides(pages) }
                Button("所选页整体上移") { moveSlides(pages, by: -1) }
                Button("所选页整体下移") { moveSlides(pages, by: 1) }
                Button("删除所选 \(pages.count) 页", role: .destructive) { pendingDeletion = pages }
                Divider()
            }
            let makeBackup = pages.contains { id in
                guard let offset = directory.position(id, in: deck.slides) else { return false }
                return !deck.slides[offset].isBackup
            }
            Button(makeBackup ? "设为备用页" : "设为正片") { setBackup(makeBackup, for: pages) }
            Button("复制此页") { duplicateSlides([row.id]) }
            Button("上移一页") { moveSlide(row.id, delta: -1) }.disabled(row.id == deck.slides.first?.id)
            Button("下移一页") { moveSlide(row.id, delta: 1) }.disabled(row.id == deck.slides.last?.id)
            if !row.section.isEmpty {
                Divider()
                Button("重命名整章…") { renameSection(row.id) }
                Button("上移整章") { moveSection(row.id, delta: -1) }
                    .disabled(adjacentSection(row.id, delta: -1) == nil || !search.isEmpty)
                Button("下移整章") { moveSection(row.id, delta: 1) }
                    .disabled(adjacentSection(row.id, delta: 1) == nil || !search.isEmpty)
            }
            Button("删除此页", role: .destructive) { deleteSlides([row.id]) }
        }
    }

    private var awaitingFirstDraw: Bool {
        if let timing = session.openTiming { return timing.firstDraw == nil }
        return false
    }

    private func firstCanvasDraw(_ time: Double, _ imageTime: Double) {
        Task { @MainActor in session.recordFirstDraw(for: documentIdentity, at: time, imageTime: imageTime) }
    }

    private var canvasSlide: Slide {
        var current = liveGraphic?.slide ?? slide
        if liveGraphic == nil {
            if let drag = activeDrag {
                if drag.duplicating {
                    current.applyDuplicateDragPreview(movingIDs: drag.movingIDs, delta: drag.delta)
                } else {
                    let dx = Double(drag.delta.width)
                    let dy = Double(drag.delta.height)
                    for idx in current.objects.indices where drag.movingIDs.contains(current.objects[idx].id) {
                        current.objects[idx].x += dx
                        current.objects[idx].y += dy
                    }
                    current.resolveConnectorAttachments()
                }
            }
            if let transform = activeTransform {
                current.applyCanvasTransform(transform)
                switch transform {
                case .resize, .multiResize, .rotate:
                    current.resolveConnectorAttachments()
                case .connector, .tableTracks:
                    break
                }
            }
        }
        return current
    }

    private var editingOmitsTextOnly: Bool {
        guard liveGraphic == nil, let editingID,
              let target = slide.objects.first(where: { $0.id == editingID }) else { return false }
        return target.kind == .rectangle || target.kind == .table
    }

    private var highlightedCanvasObjectID: UUID? {
        if let locatedObject { return locatedObject }
        if finding, editingID == nil, !search.isEmpty {
            return directory.hit(slide, search: search)?.objectID
        }
        return nil
    }

    private var handPanActive: Bool {
        spaceHeld && editingID == nil && inlineGraphic == nil && cropTarget == nil
    }

    @ViewBuilder
    private var spaceHandPanLayer: some View {
        if handPanActive {
            SpaceHandPanOverlay { delta in
                canvasPan.width = min(2_000, max(-2_000, canvasPan.width + delta.width))
                canvasPan.height = min(2_000, max(-2_000, canvasPan.height + delta.height))
            }
        }
    }

    private var workspace: some View {
        GeometryReader { geometry in
            let fitScale = max(0.1, min((geometry.size.width - 48) / deck.pageCanvas.width,
                                        (geometry.size.height - 48) / deck.pageCanvas.height))
            let actualScale = zoomPercent.map { $0 / 100 } ?? fitScale
            Group {
                if zoomPercent == nil {
                    canvasWorkspace(scale: actualScale)
                        .offset(canvasPan)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .underPageBackgroundColor))
                        .overlay { spaceHandPanLayer }
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        canvasWorkspace(scale: actualScale)
                            .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                            .overlay { spaceHandPanLayer }
                    }.background(Color(nsColor: .underPageBackgroundColor))
                }
            }
            .background(
                CanvasViewportMonitor { magnification in
                    guard inlineGraphic == nil, cropTarget == nil else { return }
                    let base = zoomPercent ?? Double(fitScale * 100)
                    let factor = max(0.2, 1.0 + Double(magnification))
                    zoomPercent = (base * factor).clamped(25...400)
                }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func canvasWorkspace(scale: CGFloat) -> some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
                .onTapGesture { clearObjectSelection() }
                ZStack(alignment: .topLeading) {
                    SlideSurface(slide: canvasSlide, images: liveGraphic?.images ?? deck.images,
                                 omittedObject: editingID, omittedTableCell: editingTableCellID,
                                 omitTextOnly: editingOmitsTextOnly, hiddenObjects: hiddenObjects,
                                 canvas: deck.pageCanvas, imageCache: liveGraphic == nil ? imageCache : nil,
                                 didDraw: awaitingFirstDraw ? firstCanvasDraw : nil)
                        .frame(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                        .clipped()
                        .shadow(color: .black.opacity(0.15), radius: 12, y: 5)
                        .accessibilityIdentifier("editor-canvas-" + slide.id.uuidString)
                        .onContinuousHover(coordinateSpace: .local) { phase in
                            if case .active(let pt) = phase {
                                canvasPointer.point = CGPoint(x: pt.x / scale, y: pt.y / scale)
                            }
                        }
                        .onTapGesture { clearObjectSelection() }
                        .gesture(objectMarqueeGesture(scale: scale))
                        .contextMenu {
                            let clickPoint = canvasPointer.point
                            Button("在此处新建文本框") {
                                insertTextBoxAtCanvasPoint(clickPoint)
                            }
                            Menu("插入形状") {
                                ForEach(SlideShapeCatalog.all) { spec in
                                    Button(spec.title) {
                                        addObject(SlideShapeCatalog.makeObject(preset: spec.preset, styleIndex: 0, canvas: deck.pageCanvas))
                                    }
                                }
                            }
                            Button("粘贴图片", action: pasteImageFromMenu)
                            Button("插入直线") { addConnector(startArrow: .none, endArrow: .none) }
                            Button("插入箭头") { addConnector(startArrow: .none, endArrow: .triangle) }
                            Button("插入双向箭头") { addConnector(startArrow: .triangle, endArrow: .triangle) }
                            Divider()
                            let lockedCount = slide.objects.filter(\.isLocked).count
                            if let clickPoint, let hitLocked = slide.lockedObjectID(at: clickPoint, excluding: hiddenObjects) {
                                Button("解锁此处对象") { unlockSpecificObjects([hitLocked]) }
                            }
                            if lockedCount > 0 {
                                Button("解锁本页全部锁定对象（\(lockedCount) 个）") { unlockAllSlideObjects() }
                            }
                            Toggle("启用参考线与吸附", isOn: $snapEnabled)
                            Button("显示所有临时隐藏对象") { hiddenObjects = [] }.disabled(hiddenObjects.isEmpty)
                        }
                    ForEach(slide.objects.filter { !$0.isLocked && !hiddenObjects.contains($0.id) }) { object in
                        objectOverlay(object, scale: scale)
                    }
                    if academicGrid {
                        AcademicGrid(step: academicStep, scale: scale)
                            .frame(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                            .allowsHitTesting(false)
                    }
                    if let guide = canvasSnap { canvasGuides(guide, scale: scale) }
                    if let drag = activeDrag {
                        let baseBounds = slide.objects
                            .filter { drag.movingIDs.contains($0.id) }
                            .reduce(CGRect.null) { $0.union($1.frame) }
                        if !baseBounds.isNull {
                            CanvasDragCoordinateBadge(
                                movedFrame: baseBounds.offsetBy(dx: drag.delta.width, dy: drag.delta.height),
                                duplicating: drag.duplicating,
                                scale: scale,
                                canvasHeight: deck.pageCanvas.height
                            )
                            .zIndex(2.5)
                        }
                    }
                    if let highlightID = highlightedCanvasObjectID,
                       let located = slide.objects.first(where: { $0.id == highlightID }),
                       !hiddenObjects.contains(located.id) {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, style: .init(lineWidth: 3, dash: [6, 3]))
                            .frame(width: located.width * scale, height: located.height * scale)
                            .position(x: located.frame.midX * scale, y: located.frame.midY * scale)
                            .allowsHitTesting(false)
                    }
                    if let objectMarquee {
                        Rectangle().fill(Color.accentColor.opacity(0.10))
                            .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1))
                            .frame(width: objectMarquee.width * scale, height: objectMarquee.height * scale)
                            .position(x: objectMarquee.midX * scale, y: objectMarquee.midY * scale)
                            .allowsHitTesting(false)
                    }
                    if let selection, editingID == nil, activeDrag == nil, selectedObjects.count < 2,
                       !slide.objects[selection].isLocked, !hiddenObjects.contains(slide.objects[selection].id) {
                        let object = slide.objects[selection]
                        if object.movie != nil {
                            MovieSurface(playback: previewPlayback, object: object, scale: scale,
                                         canvas: CGSize(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale),
                                         editing: true)
                                .onDisappear {
                                    if previewPlayback.id == object.id { previewPlayback.stop() }
                                }
                                .id(object.id).zIndex(1.5)
                        }
                        if object.kind == .connector {
                            SlideConnectorHandles(
                                object: object,
                                allObjects: slide.objects,
                                hiddenObjects: hiddenObjects,
                                scale: scale,
                                snapEnabled: snapEnabled,
                                preview: { transform in activeTransform = transform },
                                commit: { start, end, startAttachment, endAttachment in
                                    commitConnectorEndpoints(
                                        object.id,
                                        start: start,
                                        end: end,
                                        startAttachment: startAttachment,
                                        endAttachment: endAttachment
                                    )
                                }
                            )
                            .frame(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                            .id(object.id)
                            .zIndex(2)
                        } else {
                            if object.kind == .table, let table = object.table {
                                SlideTableCanvasOverlay(
                                    object: object,
                                    table: table,
                                    selectedCells: selectedTableCells,
                                    scale: scale,
                                    previewTracks: { cols, rows in
                                        activeTransform = .tableTracks(id: object.id, columns: cols, rows: rows)
                                    },
                                    clearPreview: {
                                        if activeTransform?.objectID == object.id { activeTransform = nil }
                                    },
                                    commitTracks: { updatedTable in
                                        commitTable(object.id, table: updatedTable)
                                    }
                                )
                                .frame(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                                .id("table-overlay-\(object.id.uuidString)")
                                .zIndex(1.8)
                            }
                            let canRotate = object.kind != .table && object.movie == nil && !object.canEditGraphic
                            SlideResizeHandles(
                                frame: object.frame,
                                angle: object.pictureAppearance?.angle ?? 0,
                                scale: scale,
                                proportional: object.kind == .image,
                                canRotate: canRotate,
                                autoFit: object.kind == .text ? { autoFitTextHeight(object.id) } : nil,
                                snapResize: { handle, proposed, lockAspect, centered in
                                    snapResizedFrame(
                                        original: object.frame,
                                        proposed: proposed,
                                        excluding: [object.id],
                                        handle: handle,
                                        proportional: lockAspect,
                                        fromCenter: centered
                                    )
                                },
                                previewResize: { previewFrame in
                                    if previewFrame == nil { canvasSnap = nil }
                                    activeTransform = previewFrame.map { .resize(id: object.id, frame: $0) }
                                },
                                previewRotate: { previewAngle in
                                    activeTransform = previewAngle.map { .rotate(id: object.id, angle: $0) }
                                },
                                commitRotate: { finalAngle in
                                    commitObjectRotation(object.id, angle: finalAngle)
                                }
                            ) { frame in
                                canvasSnap = nil
                                changeObjectFrame(object.id, to: frame)
                            }
                            .frame(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                            .id(object.id)
                            .zIndex(2)
                            if object.kind == .rectangle && !object.canEditGraphic && activeTransform == nil {
                                ShapeQuickFlowHandles(
                                    object: object,
                                    scale: scale,
                                    canvas: deck.pageCanvas
                                ) { edge in
                                    extendFlowFromShape(object.id, direction: edge)
                                }
                                .frame(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                                .id("flow-\(object.id.uuidString)")
                                .zIndex(2.1)
                            }
                        }
                    } else if editingID == nil, activeDrag == nil, selectedObjects.count >= 2,
                              let primary = objectID,
                              let unionBounds = MultiObjectResizePlanner.unionFrame(for: selectedObjects, in: slide.objects) {
                        SlideResizeHandles(
                            frame: unionBounds,
                            angle: 0,
                            scale: scale,
                            proportional: false,
                            canRotate: false,
                            snapResize: { handle, proposed, lockAspect, centered in
                                snapResizedFrame(
                                    original: unionBounds,
                                    proposed: proposed,
                                    excluding: selectedObjects,
                                    handle: handle,
                                    proportional: lockAspect,
                                    fromCenter: centered
                                )
                            },
                            previewResize: { previewFrame in
                                if let previewFrame {
                                    let scaleFonts = NSEvent.modifierFlags.contains(.shift)
                                    let snapshots = MultiObjectResizePlanner.scaledSnapshots(
                                        for: selectedObjects,
                                        in: slide.objects,
                                        from: unionBounds,
                                        to: previewFrame,
                                        scaleFonts: scaleFonts
                                    )
                                    activeTransform = .multiResize(primaryID: primary, items: snapshots)
                                } else {
                                    canvasSnap = nil
                                    activeTransform = nil
                                }
                            }
                        ) { finalFrame in
                            canvasSnap = nil
                            commitMultiObjectResize(from: unionBounds, to: finalFrame, scaleFonts: NSEvent.modifierFlags.contains(.shift))
                        }
                        .frame(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                        .id("multi-resize-\(primary.uuidString)-\(selectedObjects.count)")
                        .zIndex(2)

                        if activeTransform == nil {
                            let canvasSize = CGSize(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                            let barCenter = CanvasMultiSelectToolbar.placement(for: unionBounds, scale: scale, canvasSize: canvasSize)
                            CanvasMultiSelectToolbar(
                                selectedCount: selectedObjects.count,
                                isSingleGroup: singleSelectedGroupID != nil,
                                canMergeTexts: slide.canMergeTextBoxes(selectedObjects),
                                align: alignSelectedObjects,
                                distribute: distributeObjects,
                                matchSize: matchSelectedObjectSizes,
                                mergeTexts: { mergeSelectedTextObjects() },
                                toggleGroup: { toggleGroupForSelectedObjects() }
                            )
                            .position(barCenter)
                            .zIndex(2.8)
                        }
                    }
                    miniToolbarOverlay(scale: scale)
                }
                .frame(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
                .allowsHitTesting(inlineGraphic == nil)
                .dropDestination(for: URL.self) { urls, location in
                    guard !importing, !session.opening, !session.saving else { return false }
                    if urls.count == 1, let url = urls.first, CanvasImageDropPlanner.isDeckFileURL(url) {
                        session.open(url)
                        return true
                    }
                    let canvasPt = CGPoint(x: location.x / scale, y: location.y / scale)
                    return handleDroppedImageURLs(urls, at: canvasPt, allowReplace: true)
                }
                .overlay {
                    if let request = inlineGraphic, let target = slide.objects.first(where:{$0.id == request.target}) {
                        DirectChartLayer(model:request.session,object:target,scale:scale)
                    }
                }
                .coordinateSpace(name: "slideCanvas")
        }
        .frame(minWidth: deck.pageCanvas.width * scale + 32, minHeight: deck.pageCanvas.height * scale + 32)
    }

    @ViewBuilder
    private func miniToolbarOverlay(scale: CGFloat) -> some View {
        if let editingID,
           styleBrush == nil,
           let anchorRect = miniToolbarRect,
           let fmtObject = formattingObject,
           activeTextRanges.contains(where: { !$0.isEmpty }),
           let host = slide.objects.first(where: { $0.id == editingID }) {
            let cellOrigin: CGPoint = {
                if host.kind == .table,
                   let cellID = editingTableCellID,
                   let rect = host.table?.cellFrame(for: cellID, width: host.width, height: host.height) {
                    return CGPoint(x: (host.x + Double(rect.minX)) * scale, y: (host.y + Double(rect.minY)) * scale)
                }
                return CGPoint(x: host.x * scale, y: host.y * scale)
            }()
            let canvasSize = CGSize(width: deck.pageCanvas.width * scale, height: deck.pageCanvas.height * scale)
            let center = CanvasMiniToolbar.placement(for: anchorRect, objectOrigin: cellOrigin, canvasSize: canvasSize)
            CanvasMiniToolbar(
                object: fmtObject,
                ranges: activeTextRanges,
                formatCharacters: applyCharacterFormatting,
                stepSize: stepSelectedFontSize,
                toggleBullet: { formatSelectedText { $0.toggleList(in: activeTextRanges, numbered: false) } },
                paintReady: styleBrush != nil,
                paint: useStyleBrush
            )
            .position(center)
            .zIndex(3)
        }
    }

    private func clearObjectSelection() {
        focusCanvas()
        objectID = nil
        additionalObjects.removeAll()
        activeTransform = nil
        selectedTableCells = []
        tableCellAnchor = nil
        editingID = nil
        editingTableCellID = nil
        miniToolbarRect = nil
        selectedTextRanges = []
        typingStyleOverride = nil
    }

    private func chooseObject(_ id: UUID, extend: Bool = NSEvent.modifierFlags.contains(.shift)) {
        focusCanvas()
        selectedTextRanges = []
        typingStyleOverride = nil
        activeTransform = nil
        if objectID != id || extend {
            selectedTableCells = []
            tableCellAnchor = nil
        }
        if extend, let current = objectID, current != id {
            if additionalObjects.contains(id) { additionalObjects.remove(id) }
            else { additionalObjects.insert(id) }
        } else {
            objectID = id
            additionalObjects.removeAll()
        }
    }

    private func chooseGroup(_ group: UUID, primary: UUID) {
        chooseObject(primary, extend: false)
        additionalObjects = Set(slide.objects.filter { $0.groupID == group && !$0.isLocked && $0.id != primary }.map(\.id))
    }

    private var singleSelectedGroupID: UUID? {
        let members = slide.objects.filter { selectedObjects.contains($0.id) && !$0.isLocked }
        guard members.count >= 2, let group = members.first?.groupID else { return nil }
        return members.allSatisfy({ $0.groupID == group }) ? group : nil
    }

    private func toggleGroupForSelectedObjects() {
        guard selectedObjects.count >= 2 else {
            if let selection, let group = slide.objects[selection].groupID {
                ungroup(group)
            }
            return
        }
        if let group = singleSelectedGroupID {
            ungroup(group)
        } else {
            regroupObjects()
        }
    }

    private func regroupObjects() {
        let ids = selectedObjects
        guard ids.count >= 2 else { return }
        let group = UUID()
        var updated = slide
        guard let first = updated.objects.firstIndex(where: { ids.contains($0.id) }) else { return }
        let members = updated.objects.filter { ids.contains($0.id) }.map { object -> SlideObject in
            var copy = object
            if let existingGroup = copy.groupID {
                var nested = copy.nestedGroups ?? []
                nested.append(existingGroup)
                copy.nestedGroups = nested
            }
            copy.groupID = group
            return copy
        }
        updated.objects.removeAll { ids.contains($0.id) }
        updated.objects.insert(contentsOf: members, at: first)
        document.deck.slides[index] = updated
    }

    private func ungroup(_ group: UUID) {
        var updated = slide
        for index in updated.objects.indices where updated.objects[index].groupID == group {
            updated.objects[index].groupID = updated.objects[index].nestedGroups?.last
            _ = updated.objects[index].nestedGroups?.popLast()
            if updated.objects[index].nestedGroups?.isEmpty == true {
                updated.objects[index].nestedGroups = nil
            }
        }
        document.deck.slides[index] = updated
    }

    private func snapResizedFrame(
        original: CGRect,
        proposed: CGRect,
        excluding excludedIDs: Set<UUID>,
        handle: ResizeHandle,
        proportional: Bool,
        fromCenter: Bool
    ) -> CGRect {
        guard snapEnabled, !NSEvent.modifierFlags.contains(.command) else {
            if canvasSnap != nil { canvasSnap = nil }
            return proposed
        }
        let siblingAnchors = slide.objects
            .filter { !excludedIDs.contains($0.id) && !hiddenObjects.contains($0.id) && $0.isCourseFooter != true }
            .map(\.frame)
        let canvasRect = CGRect(origin: .zero, size: deck.pageCanvas.size)
        let result = CanvasSnap.resize(
            original: original,
            proposed: proposed,
            handle: handle,
            siblingAnchors: siblingAnchors,
            canvasRect: canvasRect,
            proportional: proportional,
            fromCenter: fromCenter,
            tolerance: 6
        )
        canvasSnap = result.guide
        return result.frame
    }

    private func commitMultiObjectResize(from initialBounds: CGRect, to finalBounds: CGRect, scaleFonts: Bool) {
        activeTransform = nil
        canvasSnap = nil
        guard initialBounds != finalBounds else { return }
        let snapshots = MultiObjectResizePlanner.scaledSnapshots(
            for: selectedObjects,
            in: slide.objects,
            from: initialBounds,
            to: finalBounds,
            scaleFonts: scaleFonts
        )
        guard !snapshots.isEmpty else { return }
        var updated = slide
        for idx in updated.objects.indices {
            guard let spec = snapshots[updated.objects[idx].id] else { continue }
            updated.objects[idx].applyScaledFrameAndFont(spec.frame, fontScale: spec.fontScale)
        }
        updated.resolveConnectorAttachments()
        if updated != slide {
            document.deck.slides[index] = updated
        }
    }

    private func insertTextBoxAtCanvasPoint(_ point: CGPoint?) {
        let canvas = deck.pageCanvas
        let boxWidth = min(520.0, canvas.width * 0.46)
        let boxHeight = 64.0
        let targetCenter = point ?? CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        let x = min(max(24.0, canvas.width - boxWidth - 24.0), max(24.0, Double(targetCenter.x) - boxWidth / 2))
        let y = min(max(24.0, canvas.height - boxHeight - 24.0), max(24.0, Double(targetCenter.y) - boxHeight / 2))
        let created = SlideObject(kind: .text, x: x, y: y, width: boxWidth, height: boxHeight, text: "输入文字", fontSize: 28)
        addObject(created)
        beginTextEditing(created.id, selectAll: true, clickPoint: nil, caretAtEnd: false)
    }

    @discardableResult
    private func handleDroppedImageURLs(_ urls: [URL], at canvasPoint: CGPoint, allowReplace: Bool) -> Bool {
        let loaded = CanvasImageDropPlanner.loadImages(from: urls)
        guard !loaded.isEmpty else { return false }
        focusCanvas()
        var updated = deck
        let inserted = updated.dropCanvasImages(loaded, onto: index, at: canvasPoint, allowInPlaceReplace: allowReplace)
        guard !inserted.isEmpty else { return false }
        document.deck = updated
        editingID = nil
        editingTableCellID = nil
        miniToolbarRect = nil
        selectedTextRanges = []
        objectID = inserted.first
        additionalObjects = Set(inserted.dropFirst())
        pageCommands = false
        return true
    }

    private func splitTextObjectByParagraphs(_ id: UUID) {
        var updated = slide
        let createdIDs = updated.splitTextBoxByParagraphs(id, canvas: deck.pageCanvas)
        guard createdIDs.count >= 2 else { return }
        session.breakTypingCoalescing()
        editingID = nil
        editingTableCellID = nil
        miniToolbarRect = nil
        selectedTextRanges = []
        document.deck.slides[index] = updated
        objectID = createdIDs.first
        additionalObjects = Set(createdIDs.dropFirst())
        pageCommands = false
    }

    private func mergeSelectedTextObjects() {
        var updated = slide
        guard let mergedID = updated.mergeTextBoxes(selectedObjects, canvas: deck.pageCanvas) else { return }
        session.breakTypingCoalescing()
        editingID = nil
        editingTableCellID = nil
        miniToolbarRect = nil
        selectedTextRanges = []
        document.deck.slides[index] = updated
        objectID = mergedID
        additionalObjects = []
        pageCommands = false
    }

    private func lockSelectedObjects(_ targets: Set<UUID>) {
        var updated = slide
        let lockedIDs = updated.setObjectsLocked(targets, locked: true)
        guard !lockedIDs.isEmpty else { return }
        document.deck.slides[index] = updated
        let remaining = selectedObjects.subtracting(lockedIDs)
        clearObjectSelection()
        objectID = remaining.first
        additionalObjects = Set(remaining.dropFirst())
    }

    private func unlockSpecificObjects(_ targets: Set<UUID>) {
        var updated = slide
        let unlocked = updated.setObjectsLocked(targets, locked: false)
        guard !unlocked.isEmpty else { return }
        document.deck.slides[index] = updated
        clearObjectSelection()
        objectID = unlocked.first
        additionalObjects = Set(unlocked.dropFirst())
        pageCommands = false
    }

    private func unlockAllSlideObjects() {
        var updated = slide
        let unlocked = updated.unlockAllObjects()
        guard !unlocked.isEmpty else { return }
        document.deck.slides[index] = updated
        clearObjectSelection()
        objectID = unlocked.first
        additionalObjects = Set(unlocked.dropFirst())
        pageCommands = false
    }

    private func objectMarqueeGesture(scale: CGFloat) -> some Gesture {
        func rect(_ drag: DragGesture.Value) -> CGRect {
            CGRect(x: min(drag.startLocation.x, drag.location.x) / scale,
                   y: min(drag.startLocation.y, drag.location.y) / scale,
                   width: abs(drag.translation.width) / scale, height: abs(drag.translation.height) / scale)
        }
        return DragGesture(minimumDistance: 5, coordinateSpace: .named("slideCanvas"))
            .updating($objectMarquee) { drag, frame, _ in frame = rect(drag) }
            .onEnded { drag in
                let selection = slide.objects.filter { !$0.isLocked && rect(drag).intersects($0.frame) }.map(\.id)
                clearObjectSelection()
                objectID = selection.first
                additionalObjects = Set(selection.dropFirst())
            }
    }

    private func movingObjects(forDragged id: UUID) -> Set<UUID> {
        if selectedObjects.contains(id) { return selectedObjects }
        if let group = slide.objects.first(where: { $0.id == id })?.groupID {
            return Set(slide.objects.filter { $0.groupID == group && !$0.isLocked }.map(\.id))
        }
        return [id]
    }

    private func clampedDragResult(
        for id: UUID,
        moving: Set<UUID>,
        rawDelta: CGSize,
        duplicating: Bool,
        axisLocked: Bool,
        bypassSnap: Bool
    ) -> (snap: CanvasSnap, delta: CGSize)? {
        let members = slide.objects.filter { moving.contains($0.id) }
        guard let left = members.map(\.x).min(), let right = members.map(\.x).max(),
              let top = members.map(\.y).min(), let bottom = members.map(\.y).max() else { return nil }
        let constrained = CanvasDragConstraint.constrain(rawDelta, axisLocked: axisLocked)
        var snapped = snap(
            for: id,
            moving: moving,
            delta: constrained,
            duplicating: duplicating,
            bypassSnap: bypassSnap
        )
        if axisLocked {
            if abs(rawDelta.width) >= abs(rawDelta.height) {
                snapped.delta.height = 0
                snapped.y = nil
                snapped.yLabel = nil
                snapped.ySpacing = []
            } else {
                snapped.delta.width = 0
                snapped.x = nil
                snapped.xLabel = nil
                snapped.xSpacing = []
            }
        }
        let dx = Double(snapped.delta.width).clamped((-10_000 - left)...(10_000 - right))
        let dy = Double(snapped.delta.height).clamped((-10_000 - top)...(10_000 - bottom))
        return (snapped, CGSize(width: dx, height: dy))
    }

    private func previewObjectDrag(id: UUID, rawDelta: CGSize) {
        let flags = NSEvent.modifierFlags
        let duplicating = flags.contains(.option)
        let axisLocked = flags.contains(.shift)
        let bypassSnap = flags.contains(.command)
        let moving = movingObjects(forDragged: id)
        guard let clamped = clampedDragResult(
            for: id,
            moving: moving,
            rawDelta: rawDelta,
            duplicating: duplicating,
            axisLocked: axisLocked,
            bypassSnap: bypassSnap
        ) else { return }
        if previewPlayback.id != nil && moving.contains(previewPlayback.id!) {
            previewPlayback.stop()
        }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            canvasSnap = (snapEnabled && !bypassSnap) ? clamped.snap : nil
            activeDrag = ActiveObjectDrag(primaryID: id, movingIDs: moving, delta: clamped.delta, duplicating: duplicating)
        }
    }

    private func cancelObjectDrag(id: UUID) {
        guard activeDrag?.primaryID == id else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            activeDrag = nil
            canvasSnap = nil
        }
    }

    private func moveObjects(dragged id: UUID, by delta: CGSize) {
        let flags = NSEvent.modifierFlags
        let duplicating = flags.contains(.option)
        let axisLocked = flags.contains(.shift)
        let bypassSnap = flags.contains(.command)
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            activeDrag = nil
            canvasSnap = nil
            if !selectedObjects.contains(id) {
                if let group = slide.objects.first(where: { $0.id == id })?.groupID { chooseGroup(group, primary: id) }
                else { chooseObject(id, extend: false) }
            }
            let selected = selectedObjects
            guard let clamped = clampedDragResult(
                for: id,
                moving: selected,
                rawDelta: delta,
                duplicating: duplicating,
                axisLocked: axisLocked,
                bypassSnap: bypassSnap
            ) else { return }
            let dx = Double(clamped.delta.width)
            let dy = Double(clamped.delta.height)
            guard abs(dx) > 0.0001 || abs(dy) > 0.0001 else { return }
            let stepDelta = CGSize(width: dx, height: dy)

            if duplicating {
                let targets = slide.objects.filter { selected.contains($0.id) && !$0.isLocked }
                guard !targets.isEmpty else { return }
                var updatedDeck = deck
                let box = SlideClipboard(slides: [Slide(objects: targets)], images: deck.images, canvas: deck.pageCanvas)
                let pasted = box.pastedObjects(into: &updatedDeck, offset: stepDelta)
                guard !pasted.isEmpty else { return }
                updatedDeck.slides[index].objects.append(contentsOf: pasted)
                document.deck = updatedDeck
                let newIDs = Set(pasted.map(\.id))
                objectID = pasted.first?.id
                additionalObjects = Set(pasted.dropFirst().map(\.id))
                pageCommands = false
                duplicateMemory = SmartDuplicateMemory(
                    slideID: slide.id,
                    lastPastedIDs: newIDs,
                    step: stepDelta,
                    pendingCustomStep: false
                )
            } else {
                var updated = slide
                for idx in updated.objects.indices where selected.contains(updated.objects[idx].id) {
                    updated.objects[idx].x += dx
                    updated.objects[idx].y += dy
                }
                updated.resolveConnectorAttachments()
                document.deck.slides[index] = updated
                duplicateMemory?.recordMove(on: slide.id, movedIDs: selected, delta: stepDelta)
            }
        }
    }

    private func alignSelectedObjects(_ alignment: ObjectAlignment) {
        var updated = slide
        updated.alignObjects(selectedObjects, alignment: alignment)
        if updated != slide { document.deck.slides[index] = updated }
    }

    private func matchSelectedObjectSizes(_ match: ObjectSizeMatch) {
        var updated = slide
        updated.matchObjectSizes(selectedObjects, match: match, primaryID: objectID)
        if updated != slide { document.deck.slides[index] = updated }
    }

    private func distributeObjects(horizontal: Bool) {
        let ids = selectedObjects
        var updated = slide
        let axis = horizontal ? \SlideObject.x : \SlideObject.y
        let extent = horizontal ? \SlideObject.width : \SlideObject.height
        let order = updated.objects.indices.filter { ids.contains(updated.objects[$0].id) }
            .sorted { updated.objects[$0][keyPath: axis] < updated.objects[$1][keyPath: axis] }
        guard order.count > 2, let first = order.first, let last = order.last else { return }
        let start = updated.objects[first][keyPath: axis]
        let end = updated.objects[last][keyPath: axis] + updated.objects[last][keyPath: extent]
        let occupied = order.reduce(0.0) { $0 + updated.objects[$1][keyPath: extent] }
        let gap = (end - start - occupied) / Double(order.count - 1)
        var position = start
        for member in order {
            guard abs(position) <= 10_000 else { return }
            updated.objects[member][keyPath: axis] = position
            position += updated.objects[member][keyPath: extent] + gap
        }
        updated.resolveConnectorAttachments()
        document.deck.slides[index] = updated
    }

    private func inlineEditorView(
        hostObject: SlideObject,
        renderObject: SlideObject,
        editorFrame: CGRect,
        cellID: String?,
        scale: CGFloat
    ) -> some View {
        let editorWidth = editorFrame.width * scale
        let editorHeight = editorFrame.height * scale
        let editorIdentity = cellID.map { "\(hostObject.id.uuidString)-\($0)" } ?? hostObject.id.uuidString
        return CanvasTextEditor(
            object: renderObject,
            scale: scale,
            selectAll: selectNewText,
            initialClick: initialEditPoint,
            placeCaretAtEnd: placeCaretAtEnd,
            initialSelection: initialEditSelection,
            requestedCaret: requestedCaretOffset,
            requestedSelection: requestedEditSelection,
            typingStyle: typingStyleOverride,
            edit: { value, caret in
                handleCanvasTextEdit(hostObject.id, cellID: cellID, value: value, caret: caret)
            },
            select: { ranges in
                guard editingID == hostObject.id, editingTableCellID == cellID else { return }
                if selectedTextRanges != ranges {
                    session.breakTypingCoalescing()
                    typingStyleOverride = nil
                    selectedTextRanges = ranges
                }
            },
            smartCommand: { command in
                handleCanvasSmartCommand(hostObject.id, cellID: cellID, command: command)
            },
            selectionMouseUp: {
                guard editingID == hostObject.id, editingTableCellID == cellID, styleBrush != nil else { return }
                let nonEmpty = selectedTextRanges.filter { !$0.isEmpty && $0.upperBound <= renderObject.text.utf16.count }
                if !nonEmpty.isEmpty {
                    applyStyleBrush(toEntireObject: false, keepLocked: styleBrushLocked)
                }
            },
            selectionAnchorChanged: { rect in
                guard editingID == hostObject.id, editingTableCellID == cellID else { return }
                miniToolbarRect = rect
            },
            tableTabNavigation: cellID.map { currentCell in
                { forward in switchTableCell(hostObject.id, from: currentCell, forward: forward) }
            },
            copyRichFragment: { range in
                let current = formattingObject ?? renderObject
                let fragment = current.extractRichFragment(in: range)
                return try? JSONEncoder().encode(fragment)
            },
            pasteRichFragment: { data, range in
                pasteRichTextFragment(data, into: hostObject.id, cellID: cellID, replacing: range)
            },
            finish: {
                if editingID == hostObject.id && editingTableCellID == cellID {
                    editingID = nil
                    editingTableCellID = nil
                    miniToolbarRect = nil
                }
            },
            cancel: {
                styleBrush = nil
                styleBrushLocked = false
                editingID = nil
                editingTableCellID = nil
                miniToolbarRect = nil
                selectedTextRanges = []
                typingStyleOverride = nil
            }
        )
        .id(editorIdentity)
        .frame(width: editorWidth, height: editorHeight)
        .overlay(alignment: .topTrailing) {
            if hostObject.kind == .text { overflowIndicator(hostObject) }
        }
        .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false))
        .position(x: editorFrame.minX * scale + editorWidth / 2, y: editorFrame.minY * scale + editorHeight / 2)
        .zIndex(1.2)
    }

    @ViewBuilder
    private func objectOverlay(_ object: SlideObject, scale: CGFloat) -> some View {
        let width = CGFloat(object.width) * scale
        let height = CGFloat(object.height) * scale
        if editingID == object.id {
            if object.kind == .table,
               let table = object.table,
               let cellID = editingTableCellID,
               let cell = table.cells.first(where: { $0.id == cellID }),
               let cellRect = table.cellFrame(for: cellID, width: object.width, height: object.height) {
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .overlay(Rectangle().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1.5).allowsHitTesting(false))
                    .onTapGesture(count: 1, coordinateSpace: .local) { point in
                        let localSlide = CGPoint(x: point.x / scale, y: point.y / scale)
                        guard let tapped = table.cellAt(point: localSlide, width: object.width, height: object.height) else { return }
                        let flags = NSEvent.modifierFlags
                        if flags.contains(.shift) || flags.contains(.command) {
                            focusCanvas()
                            editingID = nil
                            editingTableCellID = nil
                            miniToolbarRect = nil
                            selectedTextRanges = []
                            typingStyleOverride = nil
                            if flags.contains(.shift) {
                                let anchor = tableCellAnchor ?? cellID
                                tableCellAnchor = anchor
                                selectedTableCells = table.cellsInRegion(from: anchor, to: tapped.id)
                            } else {
                                var current = selectedTableCells.isEmpty ? Set([cellID]) : selectedTableCells
                                if !current.insert(tapped.id).inserted && current.count > 1 {
                                    current.remove(tapped.id)
                                }
                                selectedTableCells = current
                                tableCellAnchor = tapped.id
                            }
                            return
                        }
                        if let tappedRect = table.cellFrame(for: tapped.id, width: object.width, height: object.height) {
                            selectedTableCells = [tapped.id]
                            tableCellAnchor = tapped.id
                            let relativeClick = CGPoint(x: point.x - tappedRect.minX * scale, y: point.y - tappedRect.minY * scale)
                            beginTableCellEditing(object.id, cellID: tapped.id, selectAll: false, clickPoint: relativeClick)
                        }
                    }
                    .frame(width: width, height: height)
                    .position(x: object.x * scale + width / 2, y: object.y * scale + height / 2)
                    .zIndex(1)
                let cellRenderObject: SlideObject = {
                    var item = cell.textObject
                    item.id = object.id
                    return item
                }()
                inlineEditorView(
                    hostObject: object,
                    renderObject: cellRenderObject,
                    editorFrame: cellRect.offsetBy(dx: object.x, dy: object.y),
                    cellID: cellID,
                    scale: scale
                )
            } else if object.kind == .rectangle {
                inlineEditorView(
                    hostObject: object,
                    renderObject: object.asTextRenderObject,
                    editorFrame: object.frame,
                    cellID: nil,
                    scale: scale
                )
            } else {
                inlineEditorView(
                    hostObject: object,
                    renderObject: object,
                    editorFrame: object.frame,
                    cellID: nil,
                    scale: scale
                )
            }
        } else {
            let isMoving = activeDrag?.movingIDs.contains(object.id) == true
            let isDuplicating = activeDrag?.duplicating == true
            let dragOffset: CGSize = isMoving
                ? CGSize(width: (activeDrag?.delta.width ?? 0) * scale, height: (activeDrag?.delta.height ?? 0) * scale)
                : .zero
            let hideUnrotatedBorder = !isMoving && (
                activeTransform?.involves(object.id) == true ||
                (selectedObjects == [object.id] && (
                    object.kind == .connector ||
                    (object.pictureAppearance?.angle ?? 0) != 0
                ))
            )
            ObjectHitArea(object: object,
                          selected: objectID == object.id || selectedObjects.contains(object.id),
                          suppressOutline: hideUnrotatedBorder,
                          isMoving: isMoving,
                          isDuplicating: isDuplicating,
                          dragOffset: dragOffset,
                          select: { point in
                              let flags = NSEvent.modifierFlags
                              let shift = flags.contains(.shift)
                              let command = flags.contains(.command)
                              if styleBrush != nil && !shift && !object.isLocked {
                                  if object.kind == .text || (object.kind == .rectangle && object.hasShapeText == true) {
                                      chooseObject(object.id, extend: false)
                                      applyStyleBrush(toEntireObject: true, keepLocked: styleBrushLocked)
                                      return
                                  }
                              }
                              if selectedObjects == [object.id] && !object.isLocked {
                                  if object.kind == .table, let table = object.table {
                                      let localSlide = CGPoint(x: point.x / scale, y: point.y / scale)
                                      if let tapped = table.cellAt(point: localSlide, width: object.width, height: object.height) {
                                          if shift {
                                              let anchor = tableCellAnchor ?? selectedTableCells.first ?? tapped.id
                                              tableCellAnchor = anchor
                                              selectedTableCells = table.cellsInRegion(from: anchor, to: tapped.id)
                                              return
                                          }
                                          if command {
                                              var next = selectedTableCells
                                              if !next.insert(tapped.id).inserted && next.count > 1 {
                                                  next.remove(tapped.id)
                                              }
                                              selectedTableCells = next
                                              tableCellAnchor = tapped.id
                                              return
                                          }
                                          if let tappedRect = table.cellFrame(for: tapped.id, width: object.width, height: object.height) {
                                              selectedTableCells = [tapped.id]
                                              tableCellAnchor = tapped.id
                                              let rel = CGPoint(x: point.x - tappedRect.minX * scale, y: point.y - tappedRect.minY * scale)
                                              beginTableCellEditing(object.id, cellID: tapped.id, selectAll: false, clickPoint: rel)
                                              return
                                          }
                                      }
                                  }
                                  if !shift {
                                      if object.kind == .text {
                                          beginTextEditing(object.id, selectAll: false, clickPoint: point, caretAtEnd: false)
                                          return
                                      }
                                      if object.kind == .rectangle && object.hasShapeText == true && !object.canEditGraphic {
                                          beginShapeTextEditing(object.id, clickPoint: point)
                                          return
                                      }
                                  }
                              }
                              if let group = object.groupID, !shift {
                                  chooseGroup(group, primary: object.id)
                              } else {
                                  chooseObject(object.id)
                                  if !shift, selectedObjects == [object.id], object.kind == .table, let table = object.table {
                                      let localSlide = CGPoint(x: point.x / scale, y: point.y / scale)
                                      if let tapped = table.cellAt(point: localSlide, width: object.width, height: object.height) {
                                          selectedTableCells = [tapped.id]
                                          tableCellAnchor = tapped.id
                                      }
                                  }
                              }
                          },
                          edit: { point in
                              chooseObject(object.id, extend: false)
                              if object.kind == .text {
                                  beginTextEditing(object.id, selectAll: false, clickPoint: point, caretAtEnd: false)
                              } else if object.kind == .rectangle && !object.canEditGraphic {
                                  beginShapeTextEditing(object.id, clickPoint: point)
                              } else if object.kind == .table, let table = object.table {
                                  let localSlide = CGPoint(x: point.x / scale, y: point.y / scale)
                                  if let tapped = table.cellAt(point: localSlide, width: object.width, height: object.height),
                                     let tappedRect = table.cellFrame(for: tapped.id, width: object.width, height: object.height) {
                                      selectedTableCells = [tapped.id]
                                      tableCellAnchor = tapped.id
                                      let rel = CGPoint(x: point.x - tappedRect.minX * scale, y: point.y - tappedRect.minY * scale)
                                      beginTableCellEditing(object.id, cellID: tapped.id, selectAll: false, clickPoint: rel)
                                  } else {
                                      editTable = object
                                  }
                              }
                              if object.canDragCrop && !object.canEditGraphic { startCrop(object) }
                              if object.canEditGraphic {
                                  previewPlayback.stop()
                                  let request = GraphicRequest(page:slide.id,target:object.id,original:object.graphicData)
                                  request.session.firstPoint = ChartCoordinates(object).source(CGPoint(x:point.x/scale,y:point.y/scale))
                                  inlineGraphic = request
                              }
                          },
                          guide: { offset in
                              previewObjectDrag(id: object.id, rawDelta: CGSize(width: offset.width / scale, height: offset.height / scale))
                          },
                          move: { offset in
                              moveObjects(dragged: object.id, by: CGSize(width: offset.width / scale, height: offset.height / scale))
                          },
                          cancelDrag: {
                              cancelObjectDrag(id: object.id)
                          })
                .frame(width: width, height: height)
                .contextMenu {
                    let targets = selectedObjects.contains(object.id) ? selectedObjects : [object.id]
                    if object.kind == .text && !object.isLocked {
                        Button("编辑文字") {
                            chooseObject(object.id, extend: false)
                            beginTextEditing(object.id, selectAll: false, clickPoint: nil, caretAtEnd: true)
                        }
                        Button("自适应文字高度") { autoFitTextHeight(object.id) }
                        if slide.canSplitTextBoxByParagraphs(object.id) {
                            Button("按段落拆分为独立文本框") { splitTextObjectByParagraphs(object.id) }
                        }
                    }
                    if targets.count >= 2 && slide.canMergeTextBoxes(targets) {
                        Button("合并所选文本框") {
                            selectObjectSet(targets, primary: object.id)
                            mergeSelectedTextObjects()
                        }
                    }
                    if object.kind == .rectangle && !object.isLocked && !object.canEditGraphic {
                        Button(object.hasShapeText == true ? "编辑形状文字" : "添加形状文字") {
                            chooseObject(object.id, extend: false)
                            beginShapeTextEditing(object.id, clickPoint: nil)
                        }
                    }
                    if object.kind == .table && !object.isLocked, let table = object.table {
                        Menu("学术表格样式") {
                            ForEach(SlideTable.TableStylePreset.allCases) { preset in
                                Button(preset.title) { applyTablePreset(object.id, preset: preset) }
                            }
                        }
                        Menu("单元格框线") {
                            ForEach(SlideTable.CellBorderSelectionEdge.allCases) { edge in
                                Button(edge.title) { updateTableCellBorders(object.id, edge: edge) }
                            }
                        }
                        Divider()
                        if selectedObjects == [object.id] && table.canMergeCells(selectedTableCells) {
                            Button("合并所选单元格") { mergeSelectedTableCells(object.id) }
                        }
                        if selectedObjects == [object.id] && table.canSplitCells(selectedTableCells) {
                            Button("拆分合并单元格") { splitSelectedTableCells(object.id) }
                        }
                        Button("平均分布列宽") { equalizeTableTracks(object.id, axis: .column) }
                        Button("平均分布行高") { equalizeTableTracks(object.id, axis: .row) }
                        Divider()
                        Button("在末尾添加行") { appendTableRow(object.id) }
                        Button("在末尾添加列") { appendTableColumn(object.id) }
                        Button("编辑表格结构…") { editTable = object }
                    }
                    if object.canDragCrop { Button("裁剪图片…") { startCrop(object) } }
                    pictureSaveOptions(object)
                    if !object.isLocked {
                        Divider()
                        Button("复制") {
                            selectObjectSet(targets, primary: object.id)
                            pageCommands = false
                            _ = copySelection([])
                        }
                        Button("剪切") {
                            selectObjectSet(targets, primary: object.id)
                            pageCommands = false
                            _ = cutSelection([])
                        }
                        Button("克隆") {
                            selectObjectSet(targets, primary: object.id)
                            duplicateSelectedCanvasObjects()
                        }
                        if targets.count >= 2 {
                            let allSameGroup: Bool = {
                                let members = slide.objects.filter { targets.contains($0.id) }
                                guard let g = members.first?.groupID else { return false }
                                return members.allSatisfy { $0.groupID == g }
                            }()
                            Button(allSameGroup ? "解散组合" : "组合对象") {
                                selectObjectSet(targets, primary: object.id)
                                toggleGroupForSelectedObjects()
                            }
                        } else if let group = object.groupID {
                            Button("解散组合") { ungroup(group) }
                        }
                        Menu("叠放层次") {
                            ForEach(ObjectLayerStep.allCases, id: \.self) { step in
                                Button(step.title) { stepObjectLayers(for: targets, step: step) }
                            }
                        }
                        Button("锁定对象") { lockSelectedObjects(targets) }
                        Divider()
                        Button(targets.count > 1 ? "删除所选 \(targets.count) 个对象" : "删除", role: .destructive) {
                            selectObjectSet(targets, primary: object.id)
                            removeSelectedObjects()
                        }
                    }
                }
                .overlay(alignment: .topTrailing) { if objectID == object.id { overflowIndicator(object) } }
                .position(x: object.x * scale + width / 2, y: object.y * scale + height / 2)
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 5) {
            Capsule().fill(.secondary.opacity(0.45)).frame(width: 34, height: 4)
                .frame(maxWidth: .infinity)
                .frame(height: 12).contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($notesResize) { drag, value, _ in value = -Double(drag.translation.height) }
                    .onEnded { drag in notesHeight = (notesHeight - Double(drag.translation.height)).clamped(72...260) })
                .accessibilityHidden(true)
            HStack {
                Label("逐字讲稿", systemImage: "note.text").font(.headline)
                Text("第 \(index + 1) 页").font(.caption).foregroundStyle(.secondary)
                if workspaceLayout == .notes {
                    Button("上一页") { stepEditorPage(-1) }.disabled(editorPage(-1) == nil)
                    Button("下一页") { stepEditorPage(1) }.disabled(editorPage(1) == nil)
                }
                Picker("讲解标记", selection: slideBinding(\.teachingCue)) {
                    Text("无").tag(nil as Slide.TeachingCue?)
                    ForEach(Slide.TeachingCue.allCases) { cue in Text(cue.rawValue).tag(Optional(cue)) }
                }.fixedSize()
                Spacer()
                Stepper("\(Int(notesFontSize)) 磅", value: $notesFontSize, in: 12...36)
                Button("专注视图") { notesFocus = true }
                EditorPanelCloseButton(title: "关闭逐字讲稿", identifier: "close-notes-panel") { showNotes = false }
            }
            TextEditor(text: slideBinding(\.speakerNotes))
                .font(.system(size: notesFontSize))
                .scrollContentBackground(.hidden)
                .frame(minHeight: workspaceLayout == .notes ? 240 : (notesHeight + notesResize).clamped(72...260),
                       maxHeight: workspaceLayout == .notes ? .infinity : (notesHeight + notesResize).clamped(72...260))
                .accessibilityLabel("逐字讲稿")
                .accessibilityIdentifier("editor-notes-" + slide.id.uuidString)
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            HStack {
                Text(selection.map { slide.objects[$0].kind.inspectorTitle } ?? "页面属性").font(.headline)
                Spacer()
                EditorPanelCloseButton(title: "关闭右侧版面属性", identifier: "close-inspector-panel") {
                    showInspector = false
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            inspectorContents
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var inspectorContents: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        inspectorSelection
                        if selection != nil {
                            DisclosureGroup("页面属性") { pageInspectorControls.padding(.top, 7) }
                        } else { pageInspectorControls }
                    }.padding(14)
                }
                if !slide.objects.isEmpty {
                    Divider()
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) { inspectorObjectList }.padding(10)
                        }
                        .onChange(of: objectID) { _, id in
                            if let id { withAnimation(.easeInOut(duration: 0.18)) { scroll.scrollTo(id, anchor: .center) } }
                        }
                    }.frame(height: min(225, max(99, geometry.size.height * 0.36)))
                }
            }
        }.background(Color(nsColor: .controlBackgroundColor))
    }

    private var pageInspectorControls: some View {
        VStack(alignment: .leading, spacing: 9) {
                Button("幻灯片尺寸…") { canvasSheet = true }
                Button("学术引文与出处…") { citationSheet = true }
                Toggle("答案页／仅教师使用", isOn: Binding(get: { slide.teacherOnly == true }, set: {
                    slideBinding(\.teacherOnly).wrappedValue = $0 ? true : nil
                }))
                if slide.originalPDFPage != nil { Button("恢复 PDF 修复前的可编辑对象", action: restorePDFPage) }
                Toggle("课堂书签", isOn: Binding(get: { slide.bookmarked == true },
                                                   set: { slideBinding(\.bookmarked).wrappedValue = $0 ? true : nil }))
                Toggle("备用页", isOn: Binding(get: { slide.isBackup }, set: { setBackup($0, for: [slide.id]) }))
                    .help("顺序放映时跳过，可在放映中手动调出。")
                TextField("章节名称", text: slideBinding(\.section))
                TextField("本章计划（分）", value: chapterMinutes, format: .number)
                    .help("同名连续页共用计划时长，输入 0 清除。")
                colorMenu("页背景", selection: slideBinding(\.background),
                          colors: [("米白", Palette.paper), ("纯白", "FFFFFF"), ("深蓝", Palette.ink), ("淡蓝", "EDF2FC")])
        }
    }

    @ViewBuilder
    private var inspectorSelection: some View {
                if selectedObjects.count > 1 {
                    Text("已选 \(selectedObjects.count) 个对象").font(.headline)
                    if let selection, let group = slide.objects[selection].groupID,
                       slide.objects.filter({ selectedObjects.contains($0.id) }).allSatisfy({ $0.groupID == group }) {
                        Button("解散组合") { ungroup(group) }
                    } else {
                        Button("组合对象") { regroupObjects() }
                    }
                    if slide.canMergeTextBoxes(selectedObjects) {
                        Button("合并所选文本框") { mergeSelectedTextObjects() }
                    }
                    Menu("对齐与分布") {
                        ForEach(ObjectAlignment.allCases, id: \.self) { alignment in
                            Button(alignment.title) { alignSelectedObjects(alignment) }
                        }
                        Divider()
                        Button("水平等距") { distributeObjects(horizontal: true) }.disabled(selectedObjects.count < 3)
                        Button("垂直等距") { distributeObjects(horizontal: false) }.disabled(selectedObjects.count < 3)
                        Divider()
                        ForEach(ObjectSizeMatch.allCases, id: \.self) { match in
                            Button(match.title) { matchSelectedObjectSizes(match) }
                        }
                    }
                    Menu("叠放层次") {
                        ForEach(ObjectLayerStep.allCases, id: \.self) { step in
                            Button(step.title) { stepObjectLayers(for: selectedObjects, step: step) }
                        }
                    }
                    Button("锁定所选对象") { lockSelectedObjects(selectedObjects) }
                    Button("删除所选 \(selectedObjects.count) 个对象", role: .destructive) {
                        removeSelectedObjects()
                    }
                } else if let selection {
                    let object = slide.objects[selection]
                    Text(object.label).font(.headline).lineLimit(2)
                    if let group = object.groupID {
                        Button("选择整个组合") { chooseGroup(group, primary: object.id) }
                        Button("解散组合") { ungroup(group) }
                    }
                    if let source = object.decorationSource {
                        Text(source.title).font(.caption).foregroundStyle(.secondary)
                    }
                    Button(object.isLocked ? "解锁对象" : "锁定对象") {
                        editingID = nil
                        objectBinding(object.id, \.locked, fallback: nil).wrappedValue = object.isLocked ? nil : true
                    }
                    if !object.isLocked {
                        if object.kind == .text {
                            TextEditor(text: textBinding(object.id))
                                .frame(height: 82)
                                .border(.secondary.opacity(0.22))
                                .accessibilityLabel("文本框内容")
                            HStack {
                                Button("局部文字格式…") { formatText = object }.disabled(object.text.isEmpty)
                                Button("自适应高度") { autoFitTextHeight(object.id) }
                                    .help("根据当前文字内容自动调整文本框高度")
                            }
                            if slide.canSplitTextBoxByParagraphs(object.id) {
                                Button("按段落拆分为独立文本框") { splitTextObjectByParagraphs(object.id) }
                                    .help("将各段落拆分为保留局部样式与列表的独立文本框")
                            }
                            number("字号", object: object, key: \.fontSize, range: 8...200)
                            Toggle("粗体", isOn: objectBinding(object.id, \.bold, fallback: false))
                            Menu("水平对齐") {
                                Button("左对齐") { setAlignment(.left, for: object.id) }
                                Button("居中") { setAlignment(.center, for: object.id) }
                                Button("右对齐") { setAlignment(.right, for: object.id) }
                                Button("两端对齐") { setAlignment(.justified, for: object.id) }
                            }
                            Menu("垂直对齐") {
                                Button("顶端对齐") { setVerticalAnchor("t", for: object.id) }
                                Button("垂直居中") { setVerticalAnchor("ctr", for: object.id) }
                                Button("底端对齐") { setVerticalAnchor("b", for: object.id) }
                            }
                            Menu("自动调整") {
                                Button("框高随文字自动撑开") { setAutoFit(.grow, for: object.id) }
                                Button("溢出时自动缩小字号") { setAutoFit(.shrink, for: object.id) }
                                Button("固定文本框尺寸") { setAutoFit(.fixed, for: object.id) }
                            }
                        }
                        if object.kind == .image {
                            if object.movie != nil {
                                Label("选中视频可预览，放映时也可按 V 播放", systemImage: "video")
                            } else {
                                Menu("另存为图片") { pictureSaveOptions(object) }
                                cropControls(object)
                                pictureAppearanceControls(object)
                            }
                            HStack {
                                number("宽", object: object, key: \.width, range: 1...1920)
                                number("高", object: object, key: \.height, range: 1...1080)
                            }
                        } else if let table = object.table {
                            let activeCells = Set(selectedTableCells.filter { id in table.cells.contains { $0.id == id } })
                            Text("\(table.rows.count) 行 × \(table.columns.count) 列").font(.caption)
                            Menu("学术表格样式") {
                                ForEach(SlideTable.TableStylePreset.allCases) { preset in
                                    Button(preset.title) { applyTablePreset(object.id, preset: preset) }
                                }
                            }
                            Menu(activeCells.isEmpty ? "整表单元格框线" : "所选单元格框线") {
                                ForEach(SlideTable.CellBorderSelectionEdge.allCases) { edge in
                                    Button(edge.title) { updateTableCellBorders(object.id, edge: edge) }
                                }
                            }
                            if !activeCells.isEmpty {
                                Text("已选 \(activeCells.count) 个单元格（Shift+点击选区域）")
                                    .font(.caption2).foregroundStyle(.secondary)
                                HStack {
                                    Button("合并单元格") { mergeSelectedTableCells(object.id) }
                                        .disabled(!table.canMergeCells(activeCells))
                                    Button("拆分") { splitSelectedTableCells(object.id) }
                                        .disabled(!table.canSplitCells(activeCells))
                                }
                                Menu("单元格底色") {
                                    Button("无底色") { setSelectedTableCellFill(object.id, fill: nil) }
                                    Divider()
                                    ForEach([("纯白", "FFFFFF"), ("米白", Palette.paper), ("淡蓝", "EDF2FC"),
                                             ("淡灰", "F3F4F6"), ("浅绿", "E8F4F0"), ("浅红", "FCEEEB"),
                                             ("靛蓝", Palette.indigo), ("墨黑", Palette.ink)], id: \.1) { item in
                                        Button(item.0) { setSelectedTableCellFill(object.id, fill: item.1) }
                                    }
                                }
                            }
                            HStack {
                                Button("均分列宽") { equalizeTableTracks(object.id, axis: .column) }
                                Button("均分行高") { equalizeTableTracks(object.id, axis: .row) }
                            }
                            HStack {
                                Button("加一行") { appendTableRow(object.id) }
                                Button("加一列") { appendTableColumn(object.id) }
                            }
                            Button("编辑表格结构…") { editTable = object }
                        } else {
                            if object.kind == .connector { connectorControls(object) }
                            if object.kind == .rectangle && !object.canEditGraphic {
                                Picker("形状轮廓", selection: Binding(
                                    get: {
                                        let current = object.presetShape ?? "rect"
                                        return SlideShapeCatalog.all.contains(where: { $0.preset == current }) ? current : "rect"
                                    },
                                    set: { preset in
                                        updateShapeAppearance(object.id) { shape in
                                            shape.presetShape = preset == "rect" ? nil : preset
                                            if preset != "roundRect" { shape.cornerRadius = nil }
                                        }
                                    }
                                )) {
                                    ForEach(SlideShapeCatalog.all) { spec in
                                        Text(spec.title).tag(spec.preset)
                                    }
                                }
                                Toggle("空心（无填充）", isOn: Binding(
                                    get: { object.hollow == true },
                                    set: { enabled in
                                        updateShapeAppearance(object.id) { shape in
                                            shape.hollow = enabled ? true : nil
                                            if enabled && (shape.outline == nil || (shape.outline?.width ?? 0) <= 0) {
                                                shape.outline = ImportedBorder(color: shape.color, width: 2.0)
                                            }
                                        }
                                    }
                                ))
                            }
                            let colorTitle = object.kind == .text ? "文字颜色" : object.kind == .connector ? "线条颜色" : "填充颜色"
                            if object.kind != .rectangle || object.hollow != true {
                                colorMenu(colorTitle,
                                          selection: objectBinding(object.id, \.color, fallback: Palette.ink),
                                          colors: [("墨黑", Palette.ink), ("靛蓝", Palette.indigo), ("砖红", "A34E42"),
                                                   ("墨绿", "286B61"), ("淡蓝", "EDF2FC"), ("纯白", "FFFFFF")])
                            }
                            if object.kind == .rectangle && !object.canEditGraphic {
                                shapeOutlineAndRadiusControls(object)
                                Button(object.hasShapeText == true ? "编辑形状文字" : "添加形状文字") {
                                    beginShapeTextEditing(object.id, clickPoint: nil)
                                }
                                if object.hasShapeText == true {
                                    colorMenu("形状文字颜色",
                                              selection: Binding(
                                                  get: { object.resolvedTextColor },
                                                  set: { hex in
                                                      objectBinding(object.id, \.shapeTextColor, fallback: nil).wrappedValue = hex
                                                  }
                                              ),
                                              colors: [("纯白", "FFFFFF"), ("墨黑", Palette.ink), ("靛蓝", Palette.indigo),
                                                       ("砖红", "A34E42"), ("墨绿", "286B61")])
                                    Menu("垂直对齐") {
                                        Button("顶端对齐") { setVerticalAnchor("t", for: object.id) }
                                        Button("垂直居中") { setVerticalAnchor("ctr", for: object.id) }
                                        Button("底端对齐") { setVerticalAnchor("b", for: object.id) }
                                    }
                                }
                            }
                        }
                        DisclosureGroup("位置、尺寸与层次") {
                            VStack(alignment: .leading, spacing: 8) {
                                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                                    GridRow {
                                        number("X", object: object, key: \.x, range: -960...960)
                                        number("Y", object: object, key: \.y, range: -540...540)
                                    }
                                    if object.kind != .image {
                                        GridRow {
                                            number("宽", object: object, key: \.width, range: 1...1920)
                                            number("高", object: object, key: \.height, range: 1...1080)
                                        }
                                    }
                                }
                                if object.kind != .image && object.kind != .table && object.kind != .connector && !object.canEditGraphic {
                                    HStack(spacing: 4) {
                                        Text("旋转").foregroundStyle(.secondary)
                                        TextField("旋转角度", value: Binding(
                                            get: { object.pictureAppearance?.angle ?? 0 },
                                            set: { commitObjectRotation(object.id, angle: $0) }
                                        ), format: .number.precision(.fractionLength(0...1)))
                                        .labelsHidden()
                                        .textFieldStyle(.roundedBorder)
                                        .frame(minWidth: 56)
                                        Text("°").foregroundStyle(.secondary)
                                    }
                                }
                                HStack(spacing: 6) {
                                    Button("置顶") { stepObjectLayers(for: [object.id], step: .toFront) }
                                    Button("上移") { stepObjectLayers(for: [object.id], step: .forward) }
                                    Button("下移") { stepObjectLayers(for: [object.id], step: .backward) }
                                    Button("置底") { stepObjectLayers(for: [object.id], step: .toBack) }
                                }
                                .controlSize(.small)
                            }.padding(.top, 6)
                        }
                        Button("删除对象", role: .destructive) { removeObject(object.id) }
                    }
                }
    }

    @ViewBuilder
    private var inspectorObjectList: some View {
                if !slide.objects.isEmpty {
                    Text("对象").font(.headline)
                    ForEach(slide.objects.reversed()) { object in
                        Button {
                            chooseObject(object.id, extend: !object.isLocked && NSEvent.modifierFlags.contains(.shift))
                            locateOnCanvas(object)
                        } label: {
                            HStack(spacing: 6) {
                                Text(object.label).lineLimit(1)
                                Spacer(minLength: 0)
                                if object.isLocked { Image(systemName: "lock.fill").help("已锁定") }
                                if hiddenObjects.contains(object.id) { Image(systemName: "eye.slash").help("临时隐藏") }
                                if object.teacherOnly == true { Image(systemName: "person.fill").help("教师专用") }
                            }
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(5)
                        .id(object.id)
                        .background(objectID == object.id ? Color.accentColor.opacity(0.12) : .clear,
                                    in: .rect(cornerRadius: 4))
                        .contextMenu {
                            if object.canDragCrop { Button("裁剪图片…") { startCrop(object) } }
                            pictureSaveOptions(object)
                            Button("重命名对象…") { objectName = object.objectName ?? ""; renameTarget = object }
                            Button(hiddenObjects.contains(object.id) ? "显示对象" : "临时隐藏对象") {
                                if !hiddenObjects.insert(object.id).inserted { hiddenObjects.remove(object.id) }
                                if objectID == object.id { clearObjectSelection() }
                            }
                            Toggle("教师专用批注", isOn: Binding(get: { object.teacherOnly == true }, set: {
                                objectBinding(object.id, \.teacherOnly, fallback: nil).wrappedValue = $0 ? true : nil
                            }))
                        }
                        .draggable(object.id.uuidString)
                        .dropDestination(for: String.self) { values, _ in
                            guard let value = values.first, let id = UUID(uuidString: value) else { return false }
                            return moveLayer(id, onto: object.id)
                        }
                    }
                }
    }

    private func addConnector(
        startArrow: SlideConnector.Arrow = .none,
        endArrow: SlideConnector.Arrow,
        routing: SlideConnector.Routing = .straight
    ) {
        let midY = deck.pageCanvas.height * 0.34
        let startX = max(48, deck.pageCanvas.width * 0.32)
        let endX = min(deck.pageCanvas.width - 48, startX + 240)
        let offsetY = routing == .straight ? 0.0 : 28.0
        var style = SlideConnector(startArrow: startArrow, endArrow: endArrow)
        style.routing = routing
        if let line = SlideConnector.object(
            from: CGPoint(x: startX, y: midY - offsetY),
            to: CGPoint(x: endX, y: midY + offsetY),
            style: style,
            color: Palette.indigo
        ) {
            addObject(line)
        }
    }

    private func connectorControls(_ object: SlideObject) -> some View {
        let binding = objectBinding(object.id, \.connector, fallback: nil)
        func field<Value>(_ path: WritableKeyPath<SlideConnector, Value>) -> Binding<Value> {
            Binding(get: { (binding.wrappedValue ?? .init())[keyPath: path] },
                    set: { value in
                        guard var line = binding.wrappedValue else { return }
                        line[keyPath: path] = value
                        if line.isValid { binding.wrappedValue = line }
                    })
        }
        return VStack(alignment: .leading, spacing: 6) {
            Picker("连线路径", selection: field(\.routing)) {
                ForEach(SlideConnector.Routing.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("起点箭头", selection: field(\.startArrow)) {
                ForEach(SlideConnector.Arrow.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("终点箭头", selection: field(\.endArrow)) {
                ForEach(SlideConnector.Arrow.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("线型", selection: field(\.dash)) {
                ForEach(SlideConnector.Dash.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            connectorAttachmentPicker(object, start: true)
            connectorAttachmentPicker(object, start: false)
            TextField("线宽", value: field(\.weight), format: .number.precision(.fractionLength(0...2)))
                .help("线宽为 0.25 至 96 磅")
            Grid(alignment: .leading, horizontalSpacing: 8) {
                GridRow {
                    connectorEndpoint("起点 X", object: object, start: true, horizontal: true)
                    connectorEndpoint("起点 Y", object: object, start: true, horizontal: false)
                }
                GridRow {
                    connectorEndpoint("终点 X", object: object, start: false, horizontal: true)
                    connectorEndpoint("终点 Y", object: object, start: false, horizontal: false)
                }
            }
        }
    }

    private func connectorAttachmentPicker(_ object: SlideObject, start: Bool) -> some View {
        let targets = Array(slide.objects.enumerated().filter { $0.element.kind == .rectangle })
        let field = objectBinding(object.id, \.connector, fallback: nil)
        let selection = Binding<UUID?>(get: {
            let line = field.wrappedValue
            return (start ? line?.startAttachment : line?.endAttachment)?.objectID
        }, set: { id in
            guard var line = field.wrappedValue,
                  let current = slide.objects.first(where: { $0.id == object.id }) else { return }
            let ends = line.endpoints(in: current.frame)
            let link = targets.first(where: { $0.element.id == id }).map {
                SlideConnector.Attachment.nearest(on: $0.element, to: start ? ends.start : ends.end)
            }
            if start { line.startAttachment = link } else { line.endAttachment = link }
            field.wrappedValue = line
        })
        return Picker(start ? "起点连接" : "终点连接", selection: selection) {
            Text("自由端点").tag(nil as UUID?)
            ForEach(targets, id: \.element.id) { item in
                Text("\(SlideShapeCatalog.title(for: item.element.presetShape)) · 对象 \(item.offset + 1)")
                    .tag(Optional(item.element.id))
            }
        }
    }

    private func connectorEndpoint(_ title: String, object: SlideObject, start: Bool, horizontal: Bool) -> some View {
        let field = Binding<Double>(
            get: {
                guard let current = slide.objects.first(where: { $0.id == object.id }),
                      let line = current.connector else { return 0 }
                let ends = line.endpoints(in: current.frame)
                let point = start ? ends.start : ends.end
                return horizontal ? point.x : point.y
            },
            set: { value in
                guard let position = slide.objects.firstIndex(where: { $0.id == object.id }),
                      let line = slide.objects[position].connector else { return }
                let current = slide.objects[position]
                var ends = line.endpoints(in: current.frame)
                let axis: WritableKeyPath<CGPoint, CGFloat> = horizontal ? \.x : \.y
                if start { ends.start[keyPath: axis] = value } else { ends.end[keyPath: axis] = value }
                var style = line
                if start { style.startAttachment = nil } else { style.endAttachment = nil }
                guard let updated = SlideConnector.object(from: ends.start, to: ends.end, style: style, color: current.color) else { return }
                var next = current
                next.x = updated.x
                next.y = updated.y
                next.width = updated.width
                next.height = updated.height
                next.connector = updated.connector
                document.deck.slides[index].objects[position] = next
            }
        )
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: field, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden().textFieldStyle(.roundedBorder)
        }
    }

    private func pictureAppearanceControls(_ object: SlideObject) -> some View {
        let appearance = objectBinding(object.id, \.pictureAppearance, fallback: nil)
        func field<Value>(_ path: WritableKeyPath<PictureAppearance, Value>) -> Binding<Value> {
            Binding(get: { (appearance.wrappedValue ?? .init())[keyPath: path] },
                    set: { value in
                        var updated = appearance.wrappedValue ?? .init()
                        updated[keyPath: path] = value
                        if updated.isValid { appearance.wrappedValue = updated == .init() ? nil : updated }
                    })
        }
        return VStack(alignment: .leading, spacing: 6) {
            TextField("旋转角度", value: field(\.angle), format: .number.precision(.fractionLength(0...1)))
                .help("输入 −360 至 360 度，正数为顺时针。")
            Slider(value: field(\.opacity), in: 0...1, step: 0.01) {
                Text("不透明度")
            }.help("不透明度")
            Text((field(\.opacity).wrappedValue).formatted(.percent.precision(.fractionLength(0))))
                .font(.caption).foregroundStyle(.secondary)
            Toggle("水平翻转", isOn: field(\.flipHorizontal))
            Toggle("垂直翻转", isOn: field(\.flipVertical))
            Button("重置旋转、翻转和透明度") { appearance.wrappedValue = nil }
        }
    }

    private func cropControls(_ object: SlideObject) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu("图片裁剪") {
                Button("拖动裁剪框…") { startCrop(object) }.disabled(!object.canDragCrop)
                Button("等比适应图片") { setPictureFit(object, fill: false) }
                Button("等比填充画框") { setPictureFit(object, fill: true) }
                Button("重置裁剪") { objectBinding(object.id, \.pictureCrop, fallback: nil).wrappedValue = nil }
            }
            Grid(alignment: .leading) {
                GridRow { cropField("左", object, \.left, opposite: \.right)
                    cropField("右", object, \.right, opposite: \.left) }
                GridRow { cropField("上", object, \.top, opposite: \.bottom)
                    cropField("下", object, \.bottom, opposite: \.top) }
            }
        }
    }

    private func cropField(_ label: String, _ object: SlideObject, _ edge: WritableKeyPath<PictureCrop, Double>,
                           opposite: KeyPath<PictureCrop, Double>) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            TextField(label, value: Binding(
                get: { (slide.objects.first { $0.id == object.id }?.pictureCrop ?? .init())[keyPath: edge] },
                set: { value in
                    guard let position = slide.objects.firstIndex(where: { $0.id == object.id }) else { return }
                    var area = slide.objects[position].pictureCrop ?? .init()
                    area[keyPath: edge] = value.clamped(0...max(0, 0.99 - area[keyPath: opposite]))
                    document.deck.slides[index].objects[position].pictureCrop = area == .init() ? nil : area
                }), format: .percent.precision(.fractionLength(0...1)))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(minWidth: 45)
        }
    }

    private func setPictureFit(_ object: SlideObject, fill: Bool) {
        guard let id = object.imageID, let data = deck.images[id], let image = SlideDrawing.picture(data),
              let position = slide.objects.firstIndex(where: { $0.id == object.id }) else { return }
        let size = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        var updated = object
        if fill {
            let area = PictureCrop.filling(image: size, frame: object.frame.size)
            updated.pictureCrop = area == .init() ? nil : area
        } else {
            let scale = min(object.width / size.width, object.height / size.height)
            let width = max(1, size.width * scale)
            let height = max(1, size.height * scale)
            updated.x = object.frame.midX - width / 2
            updated.y = object.frame.midY - height / 2
            updated.width = width
            updated.height = height
            updated.pictureCrop = nil
        }
        if updated != object { document.deck.slides[index].objects[position] = updated }
    }

    private func changeObjectFrame(_ id: UUID, to frame: CGRect) {
        activeTransform = nil
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var object = slide.objects[position]
        guard object.frame != frame else { return }
        object.x = Double(frame.minX).clamped(-10_000...10_000)
        object.y = Double(frame.minY).clamped(-10_000...10_000)
        object.width = max(1, Double(frame.width))
        object.height = max(1, Double(frame.height))
        var updatedSlide = slide
        updatedSlide.objects[position] = object
        updatedSlide.resolveConnectorAttachments()
        document.deck.slides[index] = updatedSlide
    }

    private func commitObjectRotation(_ id: UUID, angle: Double) {
        activeTransform = nil
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        let clampedAngle = angle.clamped(-360...360)
        var updatedSlide = slide
        var appearance = updatedSlide.objects[position].pictureAppearance ?? .init()
        guard appearance.angle != clampedAngle else { return }
        appearance.angle = clampedAngle
        updatedSlide.objects[position].pictureAppearance = appearance == .init() ? nil : appearance
        updatedSlide.resolveConnectorAttachments()
        document.deck.slides[index] = updatedSlide
    }

    private func commitConnectorEndpoints(
        _ id: UUID,
        start: CGPoint,
        end: CGPoint,
        startAttachment: SlideConnector.Attachment?,
        endAttachment: SlideConnector.Attachment?
    ) {
        activeTransform = nil
        var updatedSlide = slide
        updatedSlide.applyCanvasTransform(.connector(
            id: id,
            start: start,
            end: end,
            startAttachment: startAttachment,
            endAttachment: endAttachment
        ))
        updatedSlide.resolveConnectorAttachments()
        if updatedSlide != slide {
            document.deck.slides[index] = updatedSlide
        }
    }

    private func number(_ label: String, object: SlideObject,
                        key: WritableKeyPath<SlideObject, Double>, range: ClosedRange<Double>) -> some View {
        let binding = objectBinding(object.id, key, fallback: object[keyPath: key])
        return HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            TextField(label, value: Binding(
                get: { binding.wrappedValue },
                set: { binding.wrappedValue = $0.clamped(range) }
            ), format: .number.precision(.fractionLength(0...1)))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 52)
        }
    }

    private func colorMenu(_ title: String, selection: Binding<String>,
                           colors: [(String, String)]) -> some View {
        Picker(title, selection: selection) {
            ForEach(colors, id: \.1) { color in Text(color.0).tag(color.1) }
        }
    }

    private func slideBinding<Value>(_ key: WritableKeyPath<Slide, Value>) -> Binding<Value> {
        Binding(get: { slide[keyPath: key] }, set: { document.deck.slides[index][keyPath: key] = $0 })
    }

    private func setAlignment(_ alignment: SlideParagraph.Alignment, for id: UUID) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var object = slide.objects[position]
        object.formatParagraphs(in: []) { _, paragraph in paragraph.alignment = alignment }
        document.deck.slides[index].objects[position] = object
    }

    private func setVerticalAnchor(_ anchor: String, for id: UUID) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var object = slide.objects[position]
        var layout = object.textLayout ?? .init()
        layout.anchor = anchor == "t" ? nil : anchor
        object.textLayout = layout == .init() ? nil : layout
        document.deck.slides[index].objects[position] = object
    }

    private func setAutoFit(_ mode: SlideTextLayout.AutoFit, for id: UUID) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var object = slide.objects[position]
        var layout = object.textLayout ?? .init()
        layout.autoFit = mode == .grow ? nil : mode
        object.textLayout = layout == .init() ? nil : layout
        if mode == .grow {
            let fitted = SlideText.fittedHeight(for: object)
            if fitted > object.height {
                let maxAllowed = max(object.height, min(1080, deck.pageCanvas.height - max(0, object.y) - 8))
                object.height = min(maxAllowed, fitted)
            }
        } else if mode == .shrink, SlideText.isClipped(object) {
            object = SlideText.fitImported(object)
        }
        document.deck.slides[index].objects[position] = object
    }

    private func textBinding(_ id: UUID) -> Binding<String> {
        Binding(
            get: { slide.objects.first { $0.id == id }?.text ?? "" },
            set: { value in
                guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
                var object = slide.objects[position]
                object.replaceText(with: value)
                document.deck.slides[index].objects[position] = object
            }
        )
    }

    private func objectBinding<Value>(_ id: UUID, _ key: WritableKeyPath<SlideObject, Value>,
                                      fallback: Value) -> Binding<Value> {
        Binding(
            get: { slide.objects.first { $0.id == id }?[keyPath: key] ?? fallback },
            set: { value in
                guard let i = slide.objects.firstIndex(where: { $0.id == id }) else { return }
                document.deck.slides[index].objects[i][keyPath: key] = value
            }
        )
    }

    private func addSlide(_ newSlide: Slide) {
        var next = newSlide
        next.objects = next.objects.map { SlideCanvas.widescreen.fitting($0, into: deck.pageCanvas) }
        next.section = slide.section
        if let key = slide.masterKey, let linked = deck.academicMasters?.first(where: { $0.id == key }) {
            linked.apply(&next, canvas: deck.pageCanvas, reset: true)
        }
        document.deck.slides.insert(next, at: index + 1)
        selectPages([next.id])
    }

    private static let pagePasteboard = NSPasteboard.PasteboardType("com.kongslides.clipboard.slides")
    private static let objectPasteboard = NSPasteboard.PasteboardType("com.kongslides.clipboard.object")

    private func focusCanvas() {
        pageCommands = false
        if let window = NSApp.keyWindow, window.firstResponder is NSTextView {
            window.makeFirstResponder(nil)
        }
    }

    private func applyPageJump() {
        guard let page = pendingJump else { return }
        pendingJump = nil
        guard deck.slides.indices.contains(page - 1) else { return }
        let id = deck.slides[page - 1].id
        selectPages([id])
    }

    private func editorPage(_ direction: Int) -> UUID? {
        deck.editorPage(after: index, direction: direction,
                        matching: slideFilter == .all ? nil : Set(filteredSlides.map(\.id)))
    }

    private func stepEditorPage(_ direction: Int) {
        if let target = editorPage(direction) { selectPages([target]) }
    }

    private func stepVisitHistory(backward: Bool) {
        guard let page = visitHistory.step(from: slide.id, backward: backward, available: Set(deck.slides.map(\.id))) else { return }
        activatePages(SidebarPageSelection(current: page, selected: [page], anchor: page),
                      reveal: true, recordVisit: false)
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard session.screen == .editor, inlineGraphic == nil, cropTarget == nil, !session.opening else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if modifiers.isEmpty, event.keyCode == 53 {
            if pageDragSession.active { pageDragSession.cancel(); return true }
            if finding { closeFind(); return true }
            if styleBrush != nil { styleBrush = nil; styleBrushLocked = false; return true }
            if editingID != nil {
                focusCanvas()
                editingID = nil
                editingTableCellID = nil
                miniToolbarRect = nil
                selectedTextRanges = []
                typingStyleOverride = nil
                return true
            }
            if selectedTableCells.count > 1 {
                selectedTableCells = tableCellAnchor.map { [$0] } ?? []
                return true
            }
            if !selectedObjects.isEmpty {
                clearObjectSelection()
                return true
            }
        }
        if modifiers.isEmpty, (event.keyCode == 36 || event.keyCode == 76), !pageCommands,
           editingID == nil, selectedObjects.count == 1, let selection {
            let selectedObj = slide.objects[selection]
            if !selectedObj.isLocked {
                switch selectedObj.kind {
                case .text:
                    beginTextEditing(selectedObj.id, selectAll: false, clickPoint: nil, caretAtEnd: true)
                    return true
                case .rectangle where !selectedObj.canEditGraphic:
                    beginShapeTextEditing(selectedObj.id, clickPoint: nil)
                    return true
                case .table:
                    if let firstCell = selectedObj.table?.cells.first {
                        beginTableCellEditing(selectedObj.id, cellID: firstCell.id, selectAll: true, clickPoint: nil)
                        return true
                    }
                default:
                    break
                }
            }
        }
        if (modifiers.isEmpty || modifiers == .shift), !pageCommands, editingID == nil, event.keyCode == 48 {
            if let nextID = slide.nextFocusableObjectID(after: objectID, forward: !modifiers.contains(.shift), excluding: hiddenObjects) {
                if let group = slide.objects.first(where: { $0.id == nextID })?.groupID {
                    chooseGroup(group, primary: nextID)
                } else {
                    chooseObject(nextID, extend: false)
                }
                return true
            }
        }
        if (modifiers.isEmpty || modifiers == .shift), !pageCommands, editingID == nil,
           let primary = objectID, selectedObjects.contains(primary) {
            let step: CGFloat = modifiers == .shift ? 10 : 1
            switch event.keyCode {
            case 123: moveNudgedObjects(by: CGSize(width: -step, height: 0)); return true
            case 124: moveNudgedObjects(by: CGSize(width: step, height: 0)); return true
            case 125: moveNudgedObjects(by: CGSize(width: 0, height: step)); return true
            case 126: moveNudgedObjects(by: CGSize(width: 0, height: -step)); return true
            default: break
            }
        }
        if modifiers.isEmpty {
            switch event.keyCode {
            case 116, 126: stepEditorPage(-1); return true
            case 121, 125: stepEditorPage(1); return true
            case 115, 119:
                let pages = filteredSlides
                let target = event.keyCode == 115 ? pages.first : pages.last
                if let target { selectPages([target.id]) }
                return true
            default: break
            }
        }
        let pages = selectedPages.isEmpty ? [slide.id] : selectedPages
        if modifiers.isEmpty, [51, 117].contains(event.keyCode) {
            if pageCommands { pendingDeletion = pages; return true }
            if !selectedObjects.isEmpty { removeSelectedObjects(); return true }
        }
        if editingID == nil, modifiers == [.command, .option],
           event.charactersIgnoringModifiers?.lowercased() == "l" {
            if slide.objects.contains(where: \.isLocked) {
                unlockAllSlideObjects()
                return true
            }
        }
        if !pageCommands, editingID == nil, !selectedObjects.isEmpty {
            if modifiers == [.command, .option] {
                if event.charactersIgnoringModifiers == "]" {
                    stepObjectLayers(for: selectedObjects, step: .forward)
                    return true
                }
                if event.charactersIgnoringModifiers == "[" {
                    stepObjectLayers(for: selectedObjects, step: .backward)
                    return true
                }
                if event.charactersIgnoringModifiers?.lowercased() == "g" {
                    toggleGroupForSelectedObjects()
                    return true
                }
            }
            if modifiers == [.command, .option, .shift] {
                if event.charactersIgnoringModifiers == "]" || event.keyCode == 30 {
                    stepObjectLayers(for: selectedObjects, step: .toFront)
                    return true
                }
                if event.charactersIgnoringModifiers == "[" || event.keyCode == 33 {
                    stepObjectLayers(for: selectedObjects, step: .toBack)
                    return true
                }
            }
        }
        if modifiers == [.command, .shift], ["=", "+"].contains(event.charactersIgnoringModifiers) {
            zoomPercent = ((zoomPercent ?? 100) + 25).clamped(25...400)
            return true
        }
        guard modifiers == .command else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "0":
            zoomPercent = nil
            canvasPan = .zero
            return true
        case "1":
            zoomPercent = 100
            canvasPan = .zero
            return true
        case "=", "+":
            zoomPercent = ((zoomPercent ?? 100) + 25).clamped(25...400)
            return true
        case "-":
            zoomPercent = ((zoomPercent ?? 100) - 25).clamped(25...400)
            return true
        case "x":
            return cutSelection(pages)
        case "c":
            return copySelection(pages)
        case "v":
            return pasteSelection()
        case "d":
            if pageCommands { duplicateSlides(pages); return true }
            return duplicateSelectedCanvasObjects()
        case "l":
            if !pageCommands, editingID == nil, !selectedObjects.isEmpty {
                lockSelectedObjects(selectedObjects)
                return true
            }
            return false
        case "[", "]":
            stepVisitHistory(backward: event.charactersIgnoringModifiers == "[")
            return true
        case "a":
            if pageCommands {
                selectedPageIDs = Set(visibleSlides.map(\.id))
                return true
            }
            guard editingID == nil else { return false }
            let selectable = slide.selectableObjectIDs(excluding: hiddenObjects)
            guard !selectable.isEmpty else { return false }
            clearObjectSelection()
            objectID = selectable.first
            additionalObjects = Set(selectable.dropFirst())
            return true
        default:
            return false
        }
    }

    private func selectObjectSet(_ ids: Set<UUID>, primary: UUID? = nil) {
        let valid = slide.objects.filter { ids.contains($0.id) && !$0.isLocked }.map(\.id)
        guard let head = primary.flatMap({ valid.contains($0) ? $0 : nil }) ?? valid.first else { return }
        focusCanvas()
        editingID = nil
        editingTableCellID = nil
        miniToolbarRect = nil
        selectedTextRanges = []
        typingStyleOverride = nil
        objectID = head
        additionalObjects = Set(valid.filter { $0 != head })
        pageCommands = false
    }

    @discardableResult
    private func duplicateSelectedCanvasObjects() -> Bool {
        let currentSelection = selectedObjects
        let targets = slide.objects.filter { currentSelection.contains($0.id) && !$0.isLocked }
        guard !targets.isEmpty else { return false }
        let hadRepeatingStep = duplicateMemory != nil &&
            duplicateMemory?.slideID == slide.id &&
            duplicateMemory?.lastPastedIDs == currentSelection
        let offset = SmartDuplicateMemory.nextOffset(
            memory: duplicateMemory,
            currentSlideID: slide.id,
            selectedIDs: currentSelection
        )
        var updated = deck
        let box = SlideClipboard(slides: [Slide(objects: targets)], images: deck.images, canvas: deck.pageCanvas)
        let pasted = box.pastedObjects(into: &updated, offset: offset)
        guard !pasted.isEmpty else { return false }
        updated.slides[index].objects.append(contentsOf: pasted)
        document.deck = updated
        editingID = nil
        editingTableCellID = nil
        miniToolbarRect = nil
        selectedTextRanges = []
        let newIDs = Set(pasted.map(\.id))
        objectID = pasted.first?.id
        additionalObjects = Set(pasted.dropFirst().map(\.id))
        pageCommands = false
        duplicateMemory = SmartDuplicateMemory(
            slideID: slide.id,
            lastPastedIDs: newIDs,
            step: offset,
            pendingCustomStep: !hadRepeatingStep
        )
        return true
    }

    private func moveNudgedObjects(by delta: CGSize) {
        let selected = selectedObjects
        let members = slide.objects.filter { selected.contains($0.id) }
        guard let left = members.map(\.x).min(), let right = members.map(\.x).max(),
              let top = members.map(\.y).min(), let bottom = members.map(\.y).max() else { return }
        let dx = Double(delta.width).clamped((-10_000 - left)...(10_000 - right))
        let dy = Double(delta.height).clamped((-10_000 - top)...(10_000 - bottom))
        var updated = slide
        for i in updated.objects.indices where selected.contains(updated.objects[i].id) {
            updated.objects[i].x += dx
            updated.objects[i].y += dy
        }
        updated.resolveConnectorAttachments()
        document.deck.slides[index] = updated
        duplicateMemory?.recordMove(on: slide.id, movedIDs: selected, delta: CGSize(width: dx, height: dy))
    }

    private func cutSelection(_ pages: Set<UUID>) -> Bool {
        if pageCommands {
            guard copySelection(pages) else { return false }
            pendingDeletion = pages
            return true
        }
        guard !selectedObjects.isEmpty, copySelection(pages) else { return false }
        removeSelectedObjects()
        return true
    }

    private func copySelection(_ pages: Set<UUID>) -> Bool {
        let payload: SlideClipboard
        let type: NSPasteboard.PasteboardType
        if pageCommands {
            payload = SlideClipboard(slides: deck.slides.filter { pages.contains($0.id) }, images: deck.images, canvas: deck.pageCanvas)
            type = Self.pagePasteboard
        } else {
            let targets = slide.objects.filter { selectedObjects.contains($0.id) }
            guard !targets.isEmpty else { return false }
            payload = SlideClipboard(slides: [Slide(objects: targets)], images: deck.images, canvas: deck.pageCanvas)
            type = Self.objectPasteboard
        }
        guard let data = try? JSONEncoder().encode(payload) else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setData(data, forType: type)
    }

    private func pasteSelection() -> Bool {
        let clipboard = NSPasteboard.general
        let type = pageCommands ? Self.pagePasteboard : Self.objectPasteboard
        let pasteType = clipboard.availableType(from: [type])
        guard let pasteType else {
            return pastePicture(clipboard) || pastePlainTextAsObject(clipboard)
        }
        let asObject = !pageCommands
        guard let data = clipboard.data(forType: pasteType), data.count <= 192 * 1024 * 1024 else {
            linkedError = "无法读取剪贴板中的 KongSlides 内容。"
            return true
        }
        do {
            let contents = try JSONDecoder().decode(SlideClipboard.self, from: data).validated()
            let last = deck.slides.lastIndex { selectedPages.contains($0.id) } ?? index
            insert(contents, at: asObject ? index : last + 1, asObject: asObject)
        } catch { linkedError = "剪贴板中的 KongSlides 内容无法读取。" }
        return true
    }

    private func pastePlainTextAsObject(_ clipboard: NSPasteboard) -> Bool {
        guard let raw = clipboard.string(forType: .string) else { return false }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let clipped = normalized.count > 20_000 ? String(normalized.prefix(20_000)) : normalized
        let box = SlideCanvas.widescreen.fitting(SlideObject(text: clipped, fontSize: 24), into: deck.pageCanvas)
        editingID = nil
        additionalObjects.removeAll()
        selectedTextRanges = []
        selectNewText = false
        addObject(box)
        if let pos = document.deck.slides[index].objects.firstIndex(where: { $0.id == box.id }) {
            var placed = document.deck.slides[index].objects[pos]
            let fitted = SlideText.fittedHeight(for: placed)
            let maxAllowed = max(placed.height, min(1080, deck.pageCanvas.height - max(0, placed.y) - 24))
            placed.height = min(maxAllowed, fitted)
            document.deck.slides[index].objects[pos] = placed
        }
        objectID = box.id
        return true
    }

    private func insert(_ clipboard: SlideClipboard, at position: Int, asObject: Bool) {
        var updated = deck
        if asObject {
            let pasted = clipboard.pastedObjects(into: &updated)
            guard !pasted.isEmpty else { return }
            updated.slides[index].objects.append(contentsOf: pasted)
            document.deck = updated
            editingID = nil
            editingTableCellID = nil
            miniToolbarRect = nil
            selectedTextRanges = []
            objectID = pasted.first?.id
            additionalObjects = Set(pasted.dropFirst().map(\.id))
            pageCommands = false
        } else {
            let copies = clipboard.copies(into: &updated)
            updated.slides.insert(contentsOf: copies, at: position)
            document.deck = updated
            search = ""
            selectPages(copies.map(\.id))
        }
    }

    private func chooseSidebarPage(_ id: UUID) {
        guard !pageDragSession.active && !pageDragSession.recentlyEnded else { return }
        let modifiers = NSEvent.modifierFlags
        let command = modifiers.contains(.command)
        let shift = modifiers.contains(.shift)
        let mode: SidebarPageSelection.Click = shift ? (command ? .extendRange : .range) : (command ? .toggle : .single)
        let visible = visibleSlides.map(\.id)
        var selection = SidebarPageSelection(current: slide.id,
                                             selected: selectedPages.isEmpty ? [slide.id] : selectedPages,
                                             anchor: pageSelectionAnchor ?? slide.id)
        selection.click(id, in: visible, mode: mode)
        activatePages(selection, reveal: !sidebarCards.reveal(selection.current))
    }

    private func selectPages(_ ids: [UUID], reveal: Bool = true) {
        guard let first = ids.first else { return }
        activatePages(SidebarPageSelection(current: first, selected: Set(ids), anchor: first), reveal: reveal)
    }

    private func activatePages(_ selection: SidebarPageSelection, reveal: Bool, recordVisit: Bool = true, keepFindFocus: Bool = false) {
        if recordVisit { visitHistory.visit(from: slide.id, to: selection.current) }
        if !keepFindFocus, let window = NSApp.keyWindow, window.firstResponder is NSTextView {
            window.makeFirstResponder(nil)
        }
        selectedPageIDs = selection.selected
        pageSelectionAnchor = selection.anchor
        slideID = selection.current
        session.rememberPage(selection.current, for: documentIdentity)
        objectID = nil
        additionalObjects.removeAll()
        activeTransform = nil
        selectedTableCells = []
        tableCellAnchor = nil
        editingID = nil
        editingTableCellID = nil
        pageCommands = true
        if reveal { pageToReveal = selection.current }
    }

    private func duplicateSlides(_ ids: Set<UUID>) {
        let pages = deck.slides.filter { ids.contains($0.id) }
        guard let last = deck.slides.lastIndex(where: { ids.contains($0.id) }) else { return }
        insert(SlideClipboard(slides: pages, images: deck.images, canvas: deck.pageCanvas), at: last + 1, asObject: false)
    }

    private func deleteSlides(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var updated = deck
        let current = slide.id
        updated.slides.removeAll { ids.contains($0.id) }
        if updated.slides.isEmpty { updated.slides = [Slide()] }
        let next = updated.slides.first { $0.id == current } ?? updated.slides[min(index, updated.slides.count - 1)]
        document.deck = (try? updated.validated()) ?? updated
        selectPages([next.id])
    }

    private func moveSlides(_ ids: Set<UUID>, by delta: Int) {
        var updated = deck
        updated.moveSelectedSlides(ids, by: delta)
        if updated.slides != deck.slides { document.deck = updated }
    }

    private func renameSection(_ id: UUID) {
        guard let range = sectionRange(id) else { return }
        let alert = NSAlert()
        alert.messageText = "重命名章节"
        let input = NSTextField(string: deck.slides[range.lowerBound].section)
        input.frame = CGRect(x: 0, y: 0, width: 265, height: 25)
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = deck
        for position in range { updated.slides[position].section = name }
        document.deck = updated
    }

    private func moveSlide(_ id: UUID, delta: Int) {
        guard let position = deck.slides.firstIndex(where: { $0.id == id }),
              deck.slides.indices.contains(position + delta) else { return }
        let current = slide.id
        document.deck.slides.swapAt(position, position + delta)
        slideID = current
    }

    private func reorderOverviewPages(_ moving: Set<UUID>, _ primary: UUID, _ target: UUID, _ adoptSection: Bool) -> Bool {
        var updated = deck
        guard updated.reorderSlides(moving, primary: primary, to: target, adoptSection: adoptSection) else { return false }
        let current = slide.id
        document.deck = updated
        slideID = current
        return true
    }

    private func addObject(_ object: SlideObject) {
        var inserted = object
        if inserted.kind == .text, let key = slide.masterKey, let linked = deck.academicMasters?.first(where: { $0.id == key }) {
            linked.style(&inserted, role: "正文")
        }
        document.deck.slides[index].objects.append(inserted)
        objectID = object.id
        additionalObjects.removeAll()
        selectedTableCells = []
        tableCellAnchor = nil
        pageCommands = false
    }

    private func beginTextEditing(_ id: UUID, selectAll: Bool, clickPoint: CGPoint?, caretAtEnd: Bool, selection: Range<Int>? = nil) {
        session.breakTypingCoalescing()
        editingTableCellID = nil
        miniToolbarRect = nil
        initialEditPoint = clickPoint
        initialEditSelection = selection
        placeCaretAtEnd = caretAtEnd
        requestedCaretOffset = nil
        requestedEditSelection = editingID == id ? selection : nil
        typingStyleOverride = nil
        selectNewText = selectAll
        editingID = id
    }

    private func beginShapeTextEditing(_ id: UUID, clickPoint: CGPoint?, selection: Range<Int>? = nil) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        if slide.objects[position].hasShapeText != true {
            session.breakTypingCoalescing()
            var updated = slide.objects[position]
            updated.prepareShapeForTextEditing()
            document.deck.slides[index].objects[position] = updated
            beginTextEditing(id, selectAll: selection == nil, clickPoint: nil, caretAtEnd: false, selection: selection)
        } else {
            beginTextEditing(id, selectAll: false, clickPoint: clickPoint, caretAtEnd: clickPoint == nil && selection == nil, selection: selection)
        }
    }

    private func beginTableCellEditing(_ id: UUID, cellID: String, selectAll: Bool, clickPoint: CGPoint?, selection: Range<Int>? = nil) {
        session.breakTypingCoalescing()
        miniToolbarRect = nil
        initialEditPoint = clickPoint
        initialEditSelection = selection
        placeCaretAtEnd = clickPoint == nil && !selectAll && selection == nil
        requestedCaretOffset = nil
        requestedEditSelection = (editingID == id && editingTableCellID == cellID) ? selection : nil
        typingStyleOverride = nil
        selectedTextRanges = []
        selectNewText = selectAll
        selectedTableCells = [cellID]
        tableCellAnchor = cellID
        editingTableCellID = cellID
        editingID = id
    }

    private func switchTableCell(_ id: UUID, from cellID: String, forward: Bool) -> Bool {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }),
              let table = slide.objects[position].table else { return false }
        if let nextCellID = table.adjacentCellID(from: cellID, forward: forward) {
            beginTableCellEditing(id, cellID: nextCellID, selectAll: true, clickPoint: nil)
            return true
        }
        if forward {
            let previousRows = table.rows.count
            appendTableRow(id)
            if let updatedTable = document.deck.slides[index].objects[position].table,
               updatedTable.rows.count > previousRows,
               let newFirst = updatedTable.cells.first(where: { $0.row == previousRows && $0.column == 0 }) {
                beginTableCellEditing(id, cellID: newFirst.id, selectAll: true, clickPoint: nil)
            }
            return true
        }
        return true
    }

    private func appendTableRow(_ id: UUID) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }),
              var table = slide.objects[position].table else { return }
        session.breakTypingCoalescing()
        let oldRows = max(1, table.rows.count)
        table.appendTrack(.row)
        guard table.rows.count > oldRows else { return }
        var updated = slide.objects[position]
        let rowHeight = updated.height / Double(oldRows)
        updated.height = min(1080, updated.height + rowHeight)
        updated.table = table
        document.deck.slides[index].objects[position] = updated
    }

    private func appendTableColumn(_ id: UUID) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }),
              var table = slide.objects[position].table else { return }
        session.breakTypingCoalescing()
        table.appendTrack(.column)
        document.deck.slides[index].objects[position].table = table
    }

    private func commitTable(_ id: UUID, table: SlideTable) {
        activeTransform = nil
        guard let position = slide.objects.firstIndex(where: { $0.id == id }),
              table.isValid,
              slide.objects[position].table != table else { return }
        session.breakTypingCoalescing()
        document.deck.slides[index].objects[position].table = table
    }

    private func mergeSelectedTableCells(_ id: UUID) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }),
              var table = slide.objects[position].table,
              let mergedID = table.mergeCells(selectedTableCells),
              table.isValid else { return }
        session.breakTypingCoalescing()
        editingID = nil
        editingTableCellID = nil
        document.deck.slides[index].objects[position].table = table
        selectedTableCells = [mergedID]
        tableCellAnchor = mergedID
    }

    private func splitSelectedTableCells(_ id: UUID) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }),
              var table = slide.objects[position].table,
              table.canSplitCells(selectedTableCells) else { return }
        session.breakTypingCoalescing()
        editingID = nil
        editingTableCellID = nil
        let targetCells = table.cells.filter { selectedTableCells.contains($0.id) && ($0.rowSpan > 1 || $0.columnSpan > 1) }
        table.splitCells(selectedTableCells)
        guard table.isValid else { return }
        document.deck.slides[index].objects[position].table = table
        var expanded = Set<String>()
        for item in targetCells {
            for r in item.row..<(item.row + item.rowSpan) {
                for c in item.column..<(item.column + item.columnSpan) {
                    expanded.insert("\(r):\(c)")
                }
            }
        }
        selectedTableCells = expanded
        tableCellAnchor = expanded.sorted().first
    }

    private func setSelectedTableCellFill(_ id: UUID, fill: String?) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }),
              var table = slide.objects[position].table else { return }
        var changed = false
        for idx in table.cells.indices where selectedTableCells.contains(table.cells[idx].id) {
            if table.cells[idx].fill != fill {
                table.cells[idx].fill = fill
                changed = true
            }
        }
        if changed, table.isValid {
            session.breakTypingCoalescing()
            document.deck.slides[index].objects[position].table = table
        }
    }

    private func equalizeTableTracks(_ id: UUID, axis: SlideTable.Axis) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }),
              var table = slide.objects[position].table else { return }
        table.equalizeTracks(axis)
        if table != slide.objects[position].table, table.isValid {
            session.breakTypingCoalescing()
            document.deck.slides[index].objects[position].table = table
        }
    }

    private func applyBoxAutoFit(_ object: inout SlideObject, defaultMode: SlideTextLayout.AutoFit) {
        let mode = object.textLayout?.autoFit ?? defaultMode
        switch mode {
        case .grow:
            let fitted = SlideText.fittedHeight(for: object)
            if fitted > object.height {
                let maxAllowed = max(object.height, min(1080, deck.pageCanvas.height - max(0, object.y) - 8))
                object.height = min(maxAllowed, fitted)
            }
        case .shrink:
            if SlideText.isClipped(object) {
                object = SlideText.fitImported(object)
            }
        case .fixed:
            break
        }
    }

    private func pasteRichTextFragment(_ data: Data, into id: UUID, cellID: String?, replacing range: Range<Int>) -> Bool {
        guard let fragment = try? JSONDecoder().decode(RichTextClipboardFragment.self, from: data),
              let position = slide.objects.firstIndex(where: { $0.id == id }) else { return false }
        session.breakTypingCoalescing()
        typingStyleOverride = nil
        var host = slide.objects[position]
        switch host.kind {
        case .text:
            let caret = host.insertingRichFragment(fragment, replacing: range)
            applyBoxAutoFit(&host, defaultMode: .grow)
            requestedCaretOffset = caret
            document.deck.slides[index].objects[position] = host
            return true
        case .rectangle:
            if host.hasShapeText != true { host.prepareShapeForTextEditing() }
            var renderObj = host.asTextRenderObject
            let caret = renderObj.insertingRichFragment(fragment, replacing: range)
            applyBoxAutoFit(&renderObj, defaultMode: .shrink)
            host.syncFromTextRenderObject(renderObj)
            requestedCaretOffset = caret
            document.deck.slides[index].objects[position] = host
            return true
        case .table:
            guard let cellID,
                  var table = host.table,
                  let cIdx = table.cells.firstIndex(where: { $0.id == cellID }) else { return false }
            var cellObj = table.cells[cIdx].textObject
            let caret = cellObj.insertingRichFragment(fragment, replacing: range)
            table.cells[cIdx].applyTextObject(cellObj)
            host.table = table
            requestedCaretOffset = caret
            document.deck.slides[index].objects[position] = host
            return true
        default:
            return false
        }
    }

    private func handleCanvasTextEdit(_ id: UUID, cellID: String? = nil, value: String, caret: Int) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var host = slide.objects[position]
        var target: SlideObject
        switch host.kind {
        case .table:
            guard let cellID,
                  let table = host.table,
                  let cell = table.cells.first(where: { $0.id == cellID }) else { return }
            target = cell.textObject
        case .rectangle:
            if host.hasShapeText != true { host.prepareShapeForTextEditing() }
            target = host.asTextRenderObject
        default:
            target = host
        }

        let oldText = target.text
        let pendingStyle = typingStyleOverride
        typingStyleOverride = nil
        target.replaceText(with: value, typingStyle: pendingStyle)
        if value.utf16.count == oldText.utf16.count + 1,
           caret > 0, caret <= value.utf16.count,
           (value as NSString).character(at: caret - 1) == 32,
           let adjusted = target.applyAutoListPrefix(at: caret) {
            session.breakTypingCoalescing()
            requestedCaretOffset = adjusted
        } else {
            requestedCaretOffset = nil
            let deltaCount = value.utf16.count - oldText.utf16.count
            if abs(deltaCount) >= 1 && abs(deltaCount) <= 2 {
                let typedUnit: UInt16? = (deltaCount > 0 && caret > 0 && caret <= value.utf16.count)
                    ? (value as NSString).character(at: caret - 1)
                    : nil
                session.armTypingCoalescing(
                    key: .typing(objectID: id, cellID: cellID),
                    typedUnit: typedUnit,
                    currentLength: value.utf16.count
                )
            } else {
                session.breakTypingCoalescing()
            }
        }

        switch host.kind {
        case .table:
            guard let cellID,
                  var table = host.table,
                  let cIdx = table.cells.firstIndex(where: { $0.id == cellID }) else { return }
            table.cells[cIdx].applyTextObject(target)
            host.table = table
        case .rectangle:
            applyBoxAutoFit(&target, defaultMode: .shrink)
            host.syncFromTextRenderObject(target)
        default:
            applyBoxAutoFit(&target, defaultMode: .grow)
            host = target
        }
        document.deck.slides[index].objects[position] = host
    }

    private func handleCanvasSmartCommand(_ id: UUID, cellID: String? = nil, command: CanvasTextSmartCommand) -> Bool {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return false }
        var host = slide.objects[position]
        var target: SlideObject
        switch host.kind {
        case .table:
            guard let cellID,
                  let table = host.table,
                  let cell = table.cells.first(where: { $0.id == cellID }) else { return false }
            target = cell.textObject
        case .rectangle:
            guard host.hasShapeText == true else { return false }
            target = host.asTextRenderObject
        default:
            target = host
        }
        let handled: Bool
        switch command {
        case .emptyListReturn(let caret):
            handled = target.handleEmptyListReturn(at: caret)
        case .listBackspace(let caret):
            handled = target.handleListBackspaceAtLineStart(at: caret)
        case .indent(let ranges, let increase):
            target.indentParagraphs(in: ranges, increase: increase)
            handled = true
        }
        if handled {
            session.breakTypingCoalescing()
            typingStyleOverride = nil
            switch host.kind {
            case .table:
                if let cellID, var table = host.table, let cIdx = table.cells.firstIndex(where: { $0.id == cellID }) {
                    table.cells[cIdx].applyTextObject(target)
                    host.table = table
                }
            case .rectangle:
                applyBoxAutoFit(&target, defaultMode: .shrink)
                host.syncFromTextRenderObject(target)
            default:
                applyBoxAutoFit(&target, defaultMode: .grow)
                host = target
            }
            document.deck.slides[index].objects[position] = host
        }
        return handled
    }

    private func insertTextBox() {
        let object = SlideCanvas.widescreen.fitting(SlideObject(), into: deck.pageCanvas)
        editingID = nil
        editingTableCellID = nil
        miniToolbarRect = nil
        additionalObjects.removeAll()
        selectedTextRanges = []
        addObject(object)
        beginTextEditing(object.id, selectAll: true, clickPoint: nil, caretAtEnd: false)
    }

    private func formatSelectedText(_ transform: (inout SlideObject) -> Void) {
        guard var object = formattingObject, let selection else { return }
        session.breakTypingCoalescing()
        let host = slide.objects[selection]
        let oldText = object.text
        let wasClipped = host.kind == .text && SlideText.isClipped(object)
        transform(&object)
        if oldText != object.text { selectedTextRanges = [] }
        switch host.kind {
        case .table:
            guard let cellID = editingTableCellID,
                  var table = host.table,
                  let cIdx = table.cells.firstIndex(where: { $0.id == cellID }) else { return }
            table.cells[cIdx].applyTextObject(object)
            document.deck.slides[index].objects[selection].table = table
        case .rectangle:
            var updated = host
            if updated.hasShapeText != true { updated.prepareShapeForTextEditing() }
            applyBoxAutoFit(&object, defaultMode: .shrink)
            updated.syncFromTextRenderObject(object)
            document.deck.slides[index].objects[selection] = updated
        default:
            let fitMode = object.textLayout?.autoFit ?? .grow
            if fitMode == .grow && !wasClipped && SlideText.isClipped(object) {
                let fitted = SlideText.fittedHeight(for: object)
                let maxAllowed = max(object.height, min(1080, deck.pageCanvas.height - max(0, object.y) - 8))
                object.height = min(maxAllowed, fitted)
            } else if fitMode == .shrink && SlideText.isClipped(object) {
                object = SlideText.fitImported(object)
            }
            document.deck.slides[index].objects[selection] = object
        }
    }

    private func changeLayer(_ id: UUID, front: Bool) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var updated = slide
        let object = updated.objects.remove(at: position)
        updated.objects.insert(object, at: front ? updated.objects.count : 0)
        document.deck.slides[index] = updated
    }

    private func removeObject(_ id: UUID) {
        guard slide.objects.first(where: { $0.id == id })?.isLocked != true else { return }
        var updated = deck
        updated.slides[index].objects.removeAll { $0.id == id }
        if objectID == id { objectID = nil }
        document.deck = (try? updated.validated()) ?? updated
    }

    private func moveSection(_ id: UUID, delta: Int) {
        guard let source = sectionRange(id),
              let adjacent = adjacentSection(id, delta: delta) else { return }
        let current = slide.id
        document.deck.slides.move(fromOffsets: IndexSet(integersIn: source),
                                  toOffset: delta < 0 ? adjacent.lowerBound : adjacent.upperBound)
        slideID = current
    }

    private func sectionRange(_ id: UUID) -> Range<Int>? {
        guard let position = directory.position(id, in: deck.slides) else { return nil }
        let section = deck.slides[position].section
        var first = position
        var last = position + 1
        while first > 0 && deck.slides[first - 1].section == section { first -= 1 }
        while last < deck.slides.count && deck.slides[last].section == section { last += 1 }
        return first..<last
    }

    private func adjacentSection(_ id: UUID, delta: Int) -> Range<Int>? {
        guard let range = sectionRange(id) else { return nil }
        let boundary = delta < 0 ? range.lowerBound - 1 : range.upperBound
        guard deck.slides.indices.contains(boundary) else { return nil }
        return sectionRange(deck.slides[boundary].id)
    }

    private func addVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["mp4", "mov", "m4v"].compactMap { UTType(filenameExtension: $0) }
        panel.prompt = "插入视频"
        panel.message = "视频随课件保存。支持 MP4、MOV、M4V，单个文件最大 1 GB。"
        guard panel.runModal() == .OK, let url = panel.url,
              let format = SlideMovie.Format(rawValue: url.pathExtension.lowercased()) else { return }
        let target = slide.id
        loadingMovie = true
        Task { @MainActor in
            defer { loadingMovie = false }
            do {
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      SlideMovie.accepts(size) else {
                    linkedError = "单个视频不能超过 1 GB，请先压缩或剪辑。"
                    return
                }
                let asset = AVURLAsset(url: url)
                guard try await asset.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 1600, height: 1600)
                let (poster, _) = try await generator.image(at: .zero)
                let bytes = try await Task.detached { try LargeMedia.fileBacked(Data(contentsOf: url, options: .mappedIfSafe)) }.value
                guard SlideMovie.accepts(bytes.count),
                      let png = PhotoStorage.png(poster) else { throw CocoaError(.fileReadCorruptFile) }
                guard slide.id == target, session.screen == .editor else {
                    linkedError = "当前页面已改变，请在目标页重新插入视频。"
                    return
                }
                insertPicture(poster, png: png, movie: SlideMovie(format: format, bytes: bytes),
                              name: "视频 · " + url.lastPathComponent)
            } catch { linkedError = "视频无法插入，请检查文件或转换为 H.264 格式的 MP4。\n\(error.localizedDescription)" }
        }
    }

    private func addImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = PhotoStorage.thumbnail(source), let png = PhotoStorage.png(image) else {
            linkedError = "无法读取这张图片。"
            return
        }
        insertPicture(image, png: png)
    }

    private func pasteImageFromMenu() {
        if !pastePicture(.general) { linkedError = "剪贴板中没有可读取的图片。请先复制图片或 Finder 中的图片文件。" }
    }

    private func pastePicture(_ clipboard: NSPasteboard) -> Bool {
        guard let image = PhotoStorage.pastedImage(from: clipboard), let png = PhotoStorage.png(image) else { return false }
        insertPicture(image, png: png)
        return true
    }

    private func insertPicture(_ image: CGImage, png: Data, movie: SlideMovie? = nil, name: String? = nil) {
        focusCanvas()
        var updated = deck
        let id = updated.insertPicture(png, pixelSize: CGSize(width: image.width, height: image.height), onto: index)
        if let movie, let position = updated.slides[index].objects.firstIndex(where: { $0.id == id }) {
            updated.slides[index].objects[position].movie = movie
            updated.slides[index].objects[position].objectName = name
        }
        document.deck = updated
        objectID = id
        additionalObjects = []
        editingID = nil
        pageCommands = false
    }

    private func importPowerPoint(_ placement: PowerPointPlacement) {
        guard !importing, !session.opening, !session.saving else { return }
        let panel = NSOpenPanel()
        let legacy = UTType(filenameExtension: "ppt")
        panel.allowedContentTypes = [.slidePowerPoint] + [legacy].compactMap { $0 }
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadPowerPoint(url, placement: placement, target: slide.id)
    }

    private func loadPowerPoint(_ url: URL, placement: PowerPointPlacement, target: UUID) {
        importing = true
        let status = ImportProgress()
        importProgress = status
        let task = Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try PowerPoint.readForEditor(url, progress: { completed, total in
                guard completed == total || completed % max(1, total / 150) == 0 else { return }
                Task { @MainActor in
                    status.completed = max(status.completed, completed)
                    status.total = total
                }
            })
        }
        importTask = task
        Task { @MainActor in
            defer { importing = false; importTask = nil }
            do {
                let imported = try await task.value
                guard !task.isCancelled, session.identity == documentIdentity else { return }
                let source = PowerPointPageImport(deck: imported.deck, name: url.deletingPathExtension().lastPathComponent,
                                                  target: target)
                if placement == .mergeIntoCurrent {
                    powerPointPageImport = source
                } else {
                    var updated = deck
                    let ids = updated.insertPowerPointPages(source.deck, named: source.name,
                                                           after: placement == .append ? nil : target)
                    guard let first = ids.first else {
                        linkedError = "无法插入页面。请确认目标幻灯片仍在当前课件中。"
                        return
                    }
                    try commitPowerPointImport(updated, reveal: first)
                }
            } catch {
                if !task.isCancelled, session.identity == documentIdentity {
                    linkedError = "无法导入这份 PowerPoint。\n\(error.localizedDescription)"
                }
            }
        }
    }

    private func mergePowerPointPage(_ page: UUID, from source: PowerPointPageImport) {
        do {
            var updated = deck
            guard let first = updated.mergePowerPointPage(page, from: source.deck, onto: source.target).first else {
                linkedError = "源页没有可插入的对象，或目标页已被删除。"
                return
            }
            try commitPowerPointImport(updated, reveal: source.target)
            chooseObject(first, extend: false)
        } catch {
            linkedError = error.localizedDescription
        }
    }

    private func commitPowerPointImport(_ updated: Deck, reveal page: UUID) throws {
        document.deck = try updated.validated()
        search = ""
        slideFilter = .all
        selectPages([page])
        if updated.slides.contains(where: { $0.importReport != nil }) { reviewMode = .imported }
    }

    private var chapterMinutes: Binding<Int> {
        Binding(get: {
            guard let range = sectionRange(slide.id) else { return 0 }
            return deck.slides[range.lowerBound].plannedChapterMinutes ?? 0
        }, set: { value in
            guard let range = sectionRange(slide.id), (0...600).contains(value) else { return }
            document.deck.slides[range.lowerBound].plannedChapterMinutes = value == 0 ? nil : value
        })
    }

    private func startRehearsal() {
        let sourceID = documentIdentity
        previewPlayback.stop()
        if !presenter.start(deck: deck, at: 0, onRehearsalFinished: { chapters in
            guard session.identity == sourceID else { return }
            rehearsedChapters = chapters
            rehearsalSheet = true
        }, onInkFinished: { ink in
            guard session.identity == sourceID else { return }
            lastLectureInk = ink
            if !rehearsalSheet { inkExportSheet = true }
        }) {
            linkedError = "课件中只有备用页。请先将至少一页设为正片。"
        }
    }

    private func saveDeckSnapshot() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.kongSlides]
        panel.nameFieldStringValue = session.name + "-快照"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.resolvingSymlinksInPath().standardizedFileURL != session.fileURL?.resolvingSymlinksInPath().standardizedFileURL else {
            linkedError = "请选择与当前课件不同的快照文件名。"
            return
        }
        let snapshot = document
        Task {
            do { try await Task.detached(priority: .userInitiated) { try snapshot.writeNative(to: url) }.value }
            catch { linkedError = error.localizedDescription }
        }
    }

    private func openDeckSnapshot() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.kongSlides]
        panel.prompt = "预览"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let deck = try await Task.detached(priority: .userInitiated) { try SlidesDocument.readNative(url).deck }.value
                guard session.identity == documentIdentity else { return }
                savedSnapshot = DeckSnapshot(url: url, deck: deck)
            } catch { linkedError = error.localizedDescription }
        }
    }

    private func chooseReferencePDF() { chooseReferencePDF(for: slide.id) }

    private func chooseReferencePDF(for slideID: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "对照"
        if panel.runModal() == .OK, let url = panel.url { referencePDF = ReferenceFile(url: url, selectedSlide: slideID) }
    }

    private func replaceWithReference(_ slideID: UUID, page: Int, url: URL) {
        let identity = documentIdentity
        Task { @MainActor in
            do {
                let rendered = try await Task.detached(priority: .userInitiated) {
                    guard let pdf = CGPDFDocument(url as CFURL) else { throw ReferencePDFError.unavailable }
                    let image = try ReferencePDF.image(in: pdf, page: page)
                    guard let data = PhotoStorage.png(image) else { throw ReferencePDFError.invalidPage }
                    return (data, CGSize(width: image.width, height: image.height))
                }.value
                guard session.identity == identity,
                      let index = deck.slides.firstIndex(where: { $0.id == slideID }) else { return }
                var updated = deck
                let asset = UUID()
                updated.images[asset] = rendered.0
                ReferencePDF.replace(&updated.slides[index], with: asset, size: rendered.1, canvas: updated.pageCanvas,
                                     repair: .init(pdfName: url.lastPathComponent, pdfPage: page + 1))
                document.deck = try updated.validated()
                search = ""
                selectPages([slideID])
            } catch { linkedError = error.localizedDescription }
        }
    }

    private func reviewPanel(_ mode: SlideReviewMode) -> some View {
        SlideReviewPanel(
            mode: mode,
            rows: mode == .imported ? SlideReviewRow.imported(deck) : currentPreflightRows,
            pageCount: mode == .imported ? deck.slides.filter { $0.importReport != nil }.count : preflightPageCount,
            currentPage: index + 1,
            checking: mode == .preflight && checkingPreflight,
            refresh: runPreflight,
            compare: chooseReferencePDF,
            repair: { chooseReferencePDF(for: $0.slideID) },
            exportReport: exportImportReport,
            fonts: { fontReplacementSheet = true },
            close: { reviewMode = nil },
            reveal: { row in
                guard let target = deck.slides.first(where: { $0.id == row.slideID }) else { return }
                search = ""
                editingID = nil
                selectPages([target.id])
                objectID = target.objects.first { $0.id == row.objectID }?.id
                pageCommands = objectID == nil
            }
        )
    }

    private func exportImportReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "tsv") ?? .plainText]
        panel.nameFieldStringValue = "\(session.name)-导入问题.tsv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(SlideReviewRow.exportTSV(deck).utf8).write(to: url, options: .atomic) }
        catch { linkedError = error.localizedDescription }
    }

    private var currentPreflightRows: [SlideReviewRow] {
        let pageNumber = Dictionary(uniqueKeysWithValues: deck.slides.enumerated().map { ($0.element.id, $0.offset + 1) })
        return preflightRows.compactMap { row in
            guard let page = pageNumber[row.slideID] else { return nil }
            var current = row
            current.page = page
            return current
        }
    }

    private func runPreflight() {
        reviewMode = .preflight
        guard !checkingPreflight else { return }
        let snapshot = deck
        checkingPreflight = true
        preflightRows = []
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { SlideReviewRow.preflight(snapshot) }.value
            preflightRows = result
            if session.identity == documentIdentity {
                session.recordPreflight(affectedPages: Set(result.map(\.slideID)).count)
            }
            preflightPageCount = snapshot.slides.count
            checkingPreflight = false
        }
    }

    private func saveCurrentTemplate() {
        let alert = NSAlert()
        alert.messageText = "保存当前页为教学版式"
        alert.informativeText = "版式会保存对象、图片和样式。将它用于提纲生成时，按从上到下、从左到右的顺序选用前两个文本框放置标题和正文。"
        let field = NSTextField(string: slide.title)
        field.frame = CGRect(x: 0, y: 0, width: 285, height: 25)
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { linkedError = "请输入版式名称。"; return }
        do {
            try templateStore.save(TeachingTemplate(name: name, slide: slide, images: deck.images, canvas: deck.pageCanvas))
        } catch { linkedError = "无法保存教学版式。\n\(error.localizedDescription)" }
    }

    private func setBackup(_ enabled: Bool, for ids: Set<UUID>) {
        var updated = deck
        for position in updated.slides.indices where ids.contains(updated.slides[position].id) {
            updated.slides[position].hiddenInShow = enabled ? true : nil
        }
        if updated != deck { document.deck = updated }
    }

    private func backupExportOption(for panel: NSSavePanel) -> NSButton? {
        guard deck.slides.contains(where: \.isBackup) else { return nil }
        let checkbox = NSButton(checkboxWithTitle: "包含备用页", target: nil, action: nil)
        checkbox.state = .off
        checkbox.setFrameSize(checkbox.fittingSize)
        panel.accessoryView = checkbox
        return checkbox
    }

    private func exportChapterPackage() {
        guard !slide.section.isEmpty, let range = sectionRange(slide.id) else { return }
        exportClassroomPackage(section: range, chapter: slide.section)
    }

    private func exportClassroomPackage(section: Range<Int>? = nil, chapter: String? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出到此处"
        guard panel.runModal() == .OK, let location = panel.url else { return }
        var snapshot = deck
        if let section { snapshot.slides = Array(snapshot.slides[section]) }
        let name = chapter.map { session.name + "-" + $0 } ?? session.name
        let exportDeck = snapshot
        Task { @MainActor in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try TeachingPDF.chapterPackage(exportDeck, title: name, in: location, includeEditable: section == nil)
                }.value
                exportReceipt = .init(url: result)
            } catch { exportReceipt = .init(url: location, success: false, report: [error.localizedDescription]) }
        }
    }

    private func exportTeachingPDF(_ format: TeachingPDF.Format) {
        if format != .teacher {
            switch format {
            case .studentOne: classroomSheet = .studentOne
            case .studentTwo: classroomSheet = .studentTwo
            case .studentThree, .teacher: classroomSheet = .studentThree
            case .studentFour: classroomSheet = .studentFour
            case .studentSix: classroomSheet = .studentSix
            }
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(session.name)-\(format.label).pdf"
        let backupOption = format == .teacher ? nil : backupExportOption(for: panel)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let includeBackups = backupOption?.state == .on
        let snapshot = deck
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try TeachingPDF.write(snapshot, format: format, includeBackups: includeBackups, to: url)
                }.value
                exportReceipt = .init(url: url)
            } catch { exportReceipt = .init(url: url, success: false, report: [error.localizedDescription]) }
        }
    }

    @ViewBuilder private func pictureSaveOptions(_ object:SlideObject) -> some View {
        if object.kind == .image, object.movie == nil, let id = object.imageID, let data = deck.images[id] {
            Button("另存为图片（PNG）…") { savePicture(object,data,.png) }
            Button("另存为图片（JPEG）…") { savePicture(object,data,.jpeg) }
            Button("另存课件内原图…") { savePicture(object,data,.original) }
        }
    }

    private func savePicture(_ object:SlideObject,_ data:Data,_ format:PictureExport.Format) {
        let panel = NSSavePanel()
        let type:UTType
        do { type = try PictureExport.type(format,data) }
        catch { linkedError = "无法识别图片格式，请选择另存为 PNG。"; return }
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = PictureExport.filename(object.label,page:index+1,type:type)
        panel.message = format == .original ? "保存课件中存储的图片，包含被裁剪掉的部分。" : "仅保存这张图片，保留裁剪、旋转和外观。" + (format == .jpeg ? "透明区域将使用白底。" : "")
        guard panel.runModal() == .OK,let url = panel.url else { return }
        Task { @MainActor in
            do {
                try await Task.detached(priority:.userInitiated) {
                    let bytes = try PictureExport.encode(object,data:data,format:format)
                    try bytes.write(to:url,options:.atomic)
                }.value
                exportReceipt = .init(url:url)
            } catch { exportReceipt = .init(url:url,success:false,report:[error.localizedDescription]) }
        }
    }

    private func exportProjectionPDF() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = session.name + ".pdf"
        let backupOption = backupExportOption(for: panel)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let includeBackups = backupOption?.state == .on
        let input = deck
        writeExport(at: url) {
            try SlideDrawing.pdf(input, includeBackups: includeBackups, to: url)
            return nil
        }
    }
    @ViewBuilder
    private func classroomTool(_ tool: ClassroomToolSheet) -> some View {
        switch tool {
        case .replace:
            let chapter = sectionRange(slide.id).map { Set(deck.slides[$0].map(\.id)) } ?? [slide.id]
            ReplaceDeckTextView(deck: deck, current: slide.id, chapter: chapter) { matches, replacement in
                var changed = deck
                changed.replace(matches, with: replacement)
                document.deck = changed
            }
        case .batch:
            let pages = selectedPages
            let ordered = deck.slides.filter { pages.contains($0.id) }.map(\.id)
            BatchSlideStyleView(deck: deck, pages: ordered) { size, color, background, footer in
                var changed = deck
                changed.applyBatchStyle(to: pages, titleSize: size, bodyColor: color, background: background, showFooter: footer)
                document.deck = changed
            }
        case .footer:
            CourseFooterView(deck: deck, current: index, apply: { document.deck.courseFooter = $0 },
                             settings: deck.courseFooter ?? .init(course: session.name), enabled: deck.courseFooter != nil)
        case .shows:
            ClassroomShowLibrary(deck: deck, selected: deck.slides.filter { selectedPages.contains($0.id) }.map(\.id),
                                 update: { document.deck.classroomShows = $0 }, start: { show in
                Task { @MainActor in startClassroomShow(show) }
            }, shows: deck.classroomShows ?? [])
        case .review:
            if let review = deck.classroomReview {
                ClassroomReviewView(review: review, deck: deck) { id in
                    document.deck.classroomReview?.resumePage = id
                    slideFilter = .all
                    search = ""
                    selectPages([id])
                }
            }
        case .compatibility:
            ClassroomCompatibilityView(deck: deck) { fonts, replacement, pages in
                Task { @MainActor in await exportCompatibility(fonts: fonts, replacement: replacement, flattened: pages) }
            }
        case .studentOne, .studentTwo, .studentThree, .studentFour, .studentSix:
            let format: TeachingPDF.Format = switch tool {
            case .studentOne: .studentOne
            case .studentTwo: .studentTwo
            case .studentFour: .studentFour
            case .studentSix: .studentSix
            default: .studentThree
            }
            StudentHandoutPreview(deck: deck, format: format, save: { data in
                Task { @MainActor in await saveHandout(data, title: format.label) }
            }, exportDual: { chosenFormat, backups in
                Task { @MainActor in exportDualHandoutPDFs(studentFormat: chosenFormat, includeBackups: backups) }
            })
        case .benchmark: PerformanceBenchmarkView(deck: deck)
        case .toolbar: FormattingToolbarSettings()
        }
    }

    private func startClassroomShow(_ show: ClassroomShow? = nil, fromCurrent: Bool = false) {
        let sourceID = documentIdentity
        let resume = fromCurrent ? session.activePageID : deck.classroomReview?.resumePage
        let start = resume.flatMap { page in deck.slides.firstIndex { $0.id == page } } ?? index
        previewPlayback.stop()
        if !presenter.start(deck: deck, at: start, show: show, onCorrection: { page,id,old,value in
            guard session.identity == sourceID,
                  let p = document.deck.slides.firstIndex(where:{$0.id == page}),
                  let i = document.deck.slides[p].objects.firstIndex(where:{$0.id == id && $0.text == old}) else { return false }
            document.deck.slides[p].objects[i].replaceText(with:value)
            return true
        }, onReview: { review in
            guard session.identity == sourceID else { return }
            document.deck.classroomReview = review
            session.rememberPage(review.lastPage, for: sourceID)
        }, onInkFinished: { ink in
            guard session.identity == sourceID else { return }
            lastLectureInk = ink
            inkExportSheet = true
        }) {
            linkedError = show == nil ? "请先将至少一页设为正片。" : "所选放映方案里没有可放映的页面。"
        }
    }

    private func stepObjectLayers(for ids: Set<UUID>, step: ObjectLayerStep) {
        var updated = slide
        guard updated.changeObjectLayers(ids, step: step) else { return }
        session.breakTypingCoalescing()
        document.deck.slides[index] = updated
    }

    private func removeSelectedObjects() {
        let targets = selectedObjects
        guard !targets.isEmpty else { return }
        session.breakTypingCoalescing()
        var updated = deck
        guard updated.slides[index].removeObjects(targets) else { return }
        clearObjectSelection()
        document.deck = (try? updated.validated()) ?? updated
    }

    private func applyTablePreset(_ id: UUID, preset: SlideTable.TableStylePreset) {
        guard let pos = slide.objects.firstIndex(where: { $0.id == id }),
              var table = slide.objects[pos].table else { return }
        table.applyStylePreset(preset)
        if table != slide.objects[pos].table, table.isValid {
            session.breakTypingCoalescing()
            document.deck.slides[index].objects[pos].table = table
        }
    }

    private func updateTableCellBorders(_ id: UUID, edge: SlideTable.CellBorderSelectionEdge) {
        guard let pos = slide.objects.firstIndex(where: { $0.id == id }),
              var table = slide.objects[pos].table else { return }
        let active = Set(selectedTableCells.filter { cid in table.cells.contains { $0.id == cid } })
        table.updateCellBorders(active, edge: edge)
        if table != slide.objects[pos].table, table.isValid {
            session.breakTypingCoalescing()
            document.deck.slides[index].objects[pos].table = table
        }
    }

    private func updateShapeAppearance(_ id: UUID, _ mutate: (inout SlideObject) -> Void) {
        guard let pos = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var updated = slide.objects[pos]
        mutate(&updated)
        if updated != slide.objects[pos] {
            session.breakTypingCoalescing()
            document.deck.slides[index].objects[pos] = updated
        }
    }

    @ViewBuilder
    private func shapeOutlineAndRadiusControls(_ object: SlideObject) -> some View {
        let hasOutline = (object.outline?.width ?? 0) > 0
        Toggle("形状边框", isOn: Binding(
            get: { hasOutline },
            set: { enabled in
                updateShapeAppearance(object.id) { shape in
                    if enabled {
                        shape.outline = ImportedBorder(color: shape.hollow == true ? shape.color : Palette.ink, width: 1.8)
                    } else if shape.hollow != true {
                        shape.outline = nil
                    }
                }
            }
        ))
        .disabled(object.hollow == true)

        if let border = object.outline, border.width > 0 {
            colorMenu(
                "边框颜色",
                selection: Binding(
                    get: { border.color },
                    set: { hex in
                        updateShapeAppearance(object.id) { shape in
                            shape.outline?.color = hex
                            if shape.hollow == true { shape.color = hex }
                        }
                    }
                ),
                colors: [("墨黑", Palette.ink), ("靛蓝", Palette.indigo), ("砖红", "A34E42"),
                         ("墨绿", "286B61"), ("灰蓝", "7A869A"), ("纯白", "FFFFFF")]
            )
            Picker("边框线型", selection: Binding(
                get: { border.dash ?? .solid },
                set: { dash in
                    updateShapeAppearance(object.id) { shape in
                        shape.outline?.dash = dash == .solid ? nil : dash
                    }
                }
            )) {
                ForEach([SlideConnector.Dash.solid, .dash, .dot, .dashDot, .lgDash], id: \.self) { dash in
                    Text(dash.title).tag(dash)
                }
            }
            Stepper(
                "线宽 \(border.width.formatted(.number.precision(.fractionLength(0...1)))) 磅",
                value: Binding(
                    get: { border.width },
                    set: { w in
                        updateShapeAppearance(object.id) { shape in
                            shape.outline?.width = min(40, max(0.5, w))
                        }
                    }
                ),
                in: 0.5...24,
                step: 0.5
            )
            .monospacedDigit()
        }

        if object.presetShape == nil || object.presetShape == "rect" || object.presetShape == "roundRect" {
            let currentRadius = object.cornerRadius ?? (object.presetShape == "roundRect" ? 1.0 / 6.0 : 0.0)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("圆角").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((currentRadius * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { currentRadius },
                        set: { val in
                            updateShapeAppearance(object.id) { shape in
                                if val <= 0.004 {
                                    shape.cornerRadius = nil
                                    if shape.presetShape == "roundRect" { shape.presetShape = nil }
                                } else {
                                    shape.presetShape = "roundRect"
                                    shape.cornerRadius = min(0.5, max(0, val))
                                }
                            }
                        }
                    ),
                    in: 0...0.5
                )
            }
        }
    }

    private func extendFlowFromShape(_ sourceID: UUID, direction: SlideConnector.Attachment.Edge) {
        session.breakTypingCoalescing()
        var updated = slide
        guard let newID = updated.extendFlowShape(from: sourceID, direction: direction, canvas: deck.pageCanvas) else { return }
        document.deck.slides[index] = updated
        chooseObject(newID, extend: false)
    }

    private func insertSymbolOrExpression(_ value: String, baseline: Double) {
        guard !value.isEmpty else { return }
        if let editID = editingID, let fmt = formattingObject {
            var run = currentEffectiveStyle(in: fmt)
            run.start = 0
            run.length = value.utf16.count
            run.baseline = baseline
            let fragment = RichTextClipboardFragment(text: value, runs: [run], paragraphs: [])
            let targetRange = activeTextRanges.first ?? (fmt.text.utf16.count..<fmt.text.utf16.count)
            if let data = try? JSONEncoder().encode(fragment),
               pasteRichTextFragment(data, into: editID, cellID: editingTableCellID, replacing: targetRange) {
                if let caret = requestedCaretOffset {
                    selectedTextRanges = [caret..<caret]
                }
                return
            }
        }
        if selectedObjects.count == 1, let sel = selection, !slide.objects[sel].isLocked {
            let targetObj = slide.objects[sel]
            if targetObj.kind == .text || (targetObj.kind == .rectangle && !targetObj.canEditGraphic) {
                var host = targetObj
                if host.kind == .rectangle && host.hasShapeText != true {
                    host.prepareShapeForTextEditing()
                    document.deck.slides[index].objects[sel] = host
                }
                let fmt = host.kind == .rectangle ? host.asTextRenderObject : host
                var run = fmt.baseTextStyle
                run.start = 0
                run.length = value.utf16.count
                run.baseline = baseline
                let fragment = RichTextClipboardFragment(text: value, runs: [run], paragraphs: [])
                let end = fmt.text.utf16.count
                if let data = try? JSONEncoder().encode(fragment),
                   pasteRichTextFragment(data, into: host.id, cellID: nil, replacing: end..<end) {
                    if host.kind == .rectangle {
                        beginShapeTextEditing(host.id, clickPoint: nil)
                    } else {
                        beginTextEditing(host.id, selectAll: false, clickPoint: nil, caretAtEnd: true)
                    }
                    return
                }
            }
        }
        var box = SlideCanvas.widescreen.fitting(SlideObject(text: value, fontSize: 32), into: deck.pageCanvas)
        if baseline != 0 {
            box.textRuns = [SlideTextRun(start: 0, length: value.utf16.count, size: 32, bold: false, color: Palette.ink, baseline: baseline)]
        }
        addObject(box)
        beginTextEditing(box.id, selectAll: false, clickPoint: nil, caretAtEnd: true)
    }

    private func exportAnnotatedLecturePDF(onlyAnnotated: Bool) {
        guard !lastLectureInk.isEmpty else {
            linkedError = "当前没有可导出的课堂板书记录。"
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(session.name)-\(onlyAnnotated ? "课堂板书摘录" : "含课堂板书").pdf"
        let backupOption = backupExportOption(for: panel)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let includeBackups = backupOption?.state == .on
        let input = deck
        let inkSnapshot = lastLectureInk
        writeExport(at: url) {
            try SlideDrawing.annotatedPDF(
                input,
                annotations: inkSnapshot,
                onlyAnnotatedPages: onlyAnnotated,
                includeBackups: includeBackups,
                to: url
            )
            return nil
        }
    }

    private func exportDualHandoutPDFs(studentFormat: TeachingPDF.Format, includeBackups: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "一键双出到此处"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let snapshot = deck
        let baseName = session.name
        Task { @MainActor in
            do {
                let pair = try await Task.detached(priority: .userInitiated) {
                    try TeachingPDF.writeDualHandouts(
                        snapshot,
                        studentFormat: studentFormat,
                        includeBackups: includeBackups,
                        in: folder,
                        baseName: baseName
                    )
                }.value
                exportReceipt = .init(
                    url: pair.student,
                    report: [
                        "已同时生成学生版（自动剔除答案页与教师批注）与教师讲稿版 PDF：",
                        pair.student.lastPathComponent,
                        pair.teacher.lastPathComponent
                    ]
                )
            } catch {
                exportReceipt = .init(url: folder, success: false, report: [error.localizedDescription])
            }
        }
    }

    private func exportCurrentSlidePNG() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = String(format: "%@-%03d.png", session.name, index + 1)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let targetSlide = slide
        let images = deck.images
        let canvas = deck.pageCanvas
        writeExport(at: url) {
            let png = try PictureExport.renderSlidePNG(targetSlide, images: images, canvas: canvas, scale: 2.0)
            try png.write(to: url, options: .atomic)
            return nil
        }
    }

    private func exportDeckPNGFolder(slideIDs: Set<UUID>?, withInk: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出高清 PNG 文件夹"
        let backupCheckbox: NSButton? = (slideIDs == nil && deck.slides.contains(where: \.isBackup))
            ? NSButton(checkboxWithTitle: "包含备用页", target: nil, action: nil)
            : nil
        if let backupCheckbox {
            backupCheckbox.state = .off
            backupCheckbox.setFrameSize(backupCheckbox.fittingSize)
            panel.accessoryView = backupCheckbox
        }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let includeBackups = backupCheckbox?.state == .on
        let snapshot = deck
        let baseName = session.name
        let ink = withInk ? lastLectureInk : [:]
        Task { @MainActor in
            do {
                let outDir = try await Task.detached(priority: .userInitiated) {
                    try PictureExport.exportDeckPNGs(
                        snapshot,
                        slideIDs: slideIDs,
                        includeBackups: includeBackups,
                        annotations: ink,
                        scale: 2.0,
                        in: folder,
                        baseName: baseName
                    )
                }.value
                exportReceipt = .init(url: outDir)
            } catch {
                exportReceipt = .init(url: folder, success: false, report: [error.localizedDescription])
            }
        }
    }

    private func currentEffectiveStyle(in object: SlideObject) -> SlideTextRun {
        let nonEmpty = activeTextRanges.filter { !$0.isEmpty }
        if !nonEmpty.isEmpty {
            return object.formattingStyles(in: nonEmpty).first ?? object.baseTextStyle
        }
        if let typingStyleOverride { return typingStyleOverride }
        if editingID == object.id {
            let caret = activeTextRanges.first?.lowerBound ?? object.text.utf16.count
            return object.caretTextStyle(at: caret)
        }
        return object.formattingStyles(in: []).first ?? object.baseTextStyle
    }

    private func useStyleBrush() {
        if styleBrush != nil {
            styleBrush = nil
            styleBrushLocked = false
        } else {
            copyStyleBrush(lock: NSEvent.modifierFlags.contains(.option))
        }
    }

    private func copyStyleBrush(lock: Bool) {
        guard let object = formattingObject else { return }
        var copied = currentEffectiveStyle(in: object)
        copied.size = copied.size ?? object.fontSize
        if copied.usesSystemFont != true {
            copied.fontName = copied.fontName ?? object.textLayout?.fontName
        }
        styleBrush = copied
        styleBrushLocked = lock
    }

    private func applyStyleBrush(toEntireObject: Bool, keepLocked: Bool) {
        guard let paint = styleBrush, let object = formattingObject else { return }
        let targetRanges = toEntireObject ? [] : activeTextRanges.filter { !$0.isEmpty && $0.upperBound <= object.text.utf16.count }
        guard toEntireObject || !targetRanges.isEmpty else { return }
        typingStyleOverride = nil
        formatSelectedText { target in
            target.formatCharacters(in: targetRanges) { run in
                run.size = paint.size
                run.bold = paint.bold
                run.color = paint.color
                run.fontName = paint.fontName
                run.usesSystemFont = !targetRanges.isEmpty && paint.fontName == nil ? true : paint.usesSystemFont
                run.baseline = paint.baseline
                run.characterStyle = paint.characterStyle
            }
        }
        if !keepLocked {
            styleBrush = nil
            styleBrushLocked = false
        }
    }

    private func applyCharacterFormatting(_ transform: (inout SlideTextRun) -> Void) {
        guard let object = formattingObject else { return }
        let nonEmpty = activeTextRanges.filter { !$0.isEmpty }
        if !nonEmpty.isEmpty {
            typingStyleOverride = nil
            formatSelectedText { $0.formatCharacters(in: nonEmpty, transform) }
        } else if editingID == object.id && !object.text.isEmpty {
            let caret = activeTextRanges.first?.lowerBound ?? object.text.utf16.count
            let caretBase = object.caretTextStyle(at: caret)
            var style = typingStyleOverride ?? caretBase
            transform(&style)
            typingStyleOverride = style.matchesStyle(caretBase) ? nil : style
        } else {
            typingStyleOverride = nil
            formatSelectedText { $0.formatCharacters(in: [], transform) }
        }
    }

    private func stepSelectedFontSize(_ increase: Bool) {
        guard let object = formattingObject else { return }
        let nonEmpty = activeTextRanges.filter { !$0.isEmpty }
        if !nonEmpty.isEmpty {
            typingStyleOverride = nil
            formatSelectedText { $0.stepFontSize(in: nonEmpty, increase: increase) }
        } else if editingID == object.id && !object.text.isEmpty {
            applyCharacterFormatting { run in
                run.size = SlideObject.steppedFontSize(run.size ?? object.fontSize, increase: increase)
            }
        } else {
            typingStyleOverride = nil
            formatSelectedText { $0.stepFontSize(in: [], increase: increase) }
        }
    }

    private func clearSelectedTextFormatting() {
        guard formattingObject != nil else { return }
        let nonEmpty = activeTextRanges.filter { !$0.isEmpty }
        typingStyleOverride = nil
        formatSelectedText { $0.clearCharacterFormatting(in: nonEmpty) }
    }

    private func autoFitTextHeight(_ id: UUID) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var object = slide.objects[position]
        guard object.kind == .text, !object.isLocked else { return }
        let fitted = SlideText.fittedHeight(for: object)
        guard abs(fitted - object.height) > 0.5 else { return }
        object.height = fitted
        document.deck.slides[index].objects[position] = object
    }

    private func performTextFormat(_ action: EditorFileSession.TextFormatAction) {
        guard inlineGraphic == nil, cropTarget == nil, !session.opening else { return }
        if editingID == nil, NSApp.keyWindow?.firstResponder is NSTextView { return }
        guard let object = formattingObject else { return }
        let nonEmpty = activeTextRanges.filter { !$0.isEmpty }
        let styles: [SlideTextRun] = !nonEmpty.isEmpty
            ? object.formattingStyles(in: nonEmpty)
            : (editingID == object.id ? [currentEffectiveStyle(in: object)] : object.formattingStyles(in: []))
        switch action {
        case .bold:
            let next = !(!styles.isEmpty && styles.allSatisfy(\.bold))
            applyCharacterFormatting { $0.bold = next }
        case .italic:
            let next = !(!styles.isEmpty && styles.allSatisfy { $0.characterStyle?.italic == true })
            applyCharacterFormatting {
                var c = $0.characterStyle ?? .init()
                c.italic = next
                $0.characterStyle = c == .init() ? nil : c
            }
        case .underline:
            let next = !(!styles.isEmpty && styles.allSatisfy { $0.characterStyle?.underline == true })
            applyCharacterFormatting {
                var c = $0.characterStyle ?? .init()
                c.underline = next
                $0.characterStyle = c == .init() ? nil : c
            }
        case .strikethrough:
            let next = !(!styles.isEmpty && styles.allSatisfy { $0.characterStyle?.strikethrough == true })
            applyCharacterFormatting {
                var c = $0.characterStyle ?? .init()
                c.strikethrough = next
                $0.characterStyle = c == .init() ? nil : c
            }
        case .superscript:
            let next = (!styles.isEmpty && styles.allSatisfy { $0.baseline > 0 }) ? 0.0 : 0.3
            applyCharacterFormatting { $0.baseline = next }
        case .subscriptText:
            let next = (!styles.isEmpty && styles.allSatisfy { $0.baseline < 0 }) ? 0.0 : -0.25
            applyCharacterFormatting { $0.baseline = next }
        case .largerSize:
            stepSelectedFontSize(true)
        case .smallerSize:
            stepSelectedFontSize(false)
        case .clearFormatting:
            clearSelectedTextFormatting()
        case .bulletList:
            formatSelectedText { $0.toggleList(in: activeTextRanges, numbered: false) }
        case .numberedList:
            formatSelectedText { $0.toggleList(in: activeTextRanges, numbered: true) }
        case .increaseIndent:
            formatSelectedText { $0.indentParagraphs(in: activeTextRanges, increase: true) }
        case .decreaseIndent:
            formatSelectedText { $0.indentParagraphs(in: activeTextRanges, increase: false) }
        case .alignLeft:
            formatSelectedText { $0.formatParagraphs(in: activeTextRanges) { _, p in p.alignment = .left } }
        case .alignCenter:
            formatSelectedText { $0.formatParagraphs(in: activeTextRanges) { _, p in p.alignment = .center } }
        case .alignRight:
            formatSelectedText { $0.formatParagraphs(in: activeTextRanges) { _, p in p.alignment = .right } }
        case .alignJustified:
            formatSelectedText { $0.formatParagraphs(in: activeTextRanges) { _, p in p.alignment = .justified } }
        case .alignTop:
            formatSelectedText {
                var layout = $0.textLayout ?? .init()
                layout.anchor = nil
                $0.textLayout = layout == .init() ? nil : layout
            }
        case .alignMiddle:
            formatSelectedText {
                var layout = $0.textLayout ?? .init()
                layout.anchor = "ctr"
                $0.textLayout = layout
            }
        case .alignBottom:
            formatSelectedText {
                var layout = $0.textLayout ?? .init()
                layout.anchor = "b"
                $0.textLayout = layout
            }
        case .copyFormat:
            copyStyleBrush(lock: false)
        case .pasteFormat:
            if styleBrush != nil {
                applyStyleBrush(toEntireObject: nonEmpty.isEmpty, keepLocked: true)
            }
        case .autoFitGrow:
            formatSelectedText {
                var layout = $0.textLayout ?? .init()
                layout.autoFit = nil
                $0.textLayout = layout == .init() ? nil : layout
            }
        case .autoFitShrink:
            formatSelectedText {
                var layout = $0.textLayout ?? .init()
                layout.autoFit = .shrink
                $0.textLayout = layout
            }
        case .autoFitNone:
            formatSelectedText {
                var layout = $0.textLayout ?? .init()
                layout.autoFit = .fixed
                $0.textLayout = layout
            }
        case .autoFitHeight:
            autoFitTextHeight(object.id)
        }
    }

    private func snap(
        for id: UUID,
        moving: Set<UUID>? = nil,
        delta: CGSize,
        duplicating: Bool = false,
        bypassSnap: Bool = false
    ) -> CanvasSnap {
        guard snapEnabled, !bypassSnap,
              let object = slide.objects.first(where: { $0.id == id }) else { return .init(delta: delta) }
        let movingSet = moving ?? movingObjects(forDragged: id)
        let frame = slide.objects.filter { movingSet.contains($0.id) }.reduce(CGRect.null) { $0.union($1.frame) }
        let anchors = slide.objects.filter {
            (duplicating || !movingSet.contains($0.id)) && !hiddenObjects.contains($0.id) && $0.isCourseFooter != true
        }.map(\.frame)
        var snap = CanvasSnap.move(frame.isNull ? object.frame : frame, by: delta,
                               anchors: anchors + [CGRect(origin: .zero, size: deck.pageCanvas.size)], tolerance: 6)
        if academicGrid { snap.applyGrid(frame.isNull ? object.frame : frame, step: academicStep) }
        return snap
    }

    @ViewBuilder
    private func overflowIndicator(_ object: SlideObject) -> some View {
        if object.kind == .text && SlideText.isClipped(object) {
            Menu {
                Button("增高文本框") { repairOverflow(object.id, action: .grow) }
                Button("缩小字号") { repairOverflow(object.id, action: .shrink) }
                Button("拆到续页") { repairOverflow(object.id, action: .split) }
            } label: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(3)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("文本溢出。选择处理方式。")
            .accessibilityLabel("处理文本溢出")
            .offset(x: object.frame.maxX < deck.pageCanvas.width - 15 ? 10 : -1,
                    y: object.y > 18 ? -14 : -2)
        }
    }

    private func repairOverflow(_ id: UUID, action: ClassroomOverflowAction) {
        guard let position = slide.objects.firstIndex(where: { $0.id == id }) else { return }
        var revised = deck
        let object = slide.objects[position]
        switch action {
        case .grow:
            var changed = object
            let limit = max(changed.height, deck.pageCanvas.height - changed.y - 8)
            while SlideText.isClipped(changed) && changed.height < limit { changed.height = min(limit, changed.height + 14) }
            revised.slides[index].objects[position] = changed
        case .shrink:
            var changed = object
            while SlideText.isClipped(changed) && changed.fontSize > 8 {
                let next = max(8, changed.fontSize - 1)
                changed.formatCharacters(in: []) { $0.size = max(8, min(next, $0.size ?? next)) }
            }
            revised.slides[index].objects[position] = changed
        case .split:
            guard let divided = SlideText.splitOverflow(object, continuationHeight: deck.pageCanvas.height - 48) else {
                linkedError = "当前文本框无法容纳完整文字。请先加高文本框或缩小字号。"
                return
            }
            revised.slides[index].objects[position] = divided.first
            var continuation = slide
            continuation.id = UUID()
            continuation.objects = divided.continuations
            continuation.speakerNotes = ""
            continuation.bookmarked = nil
            continuation.importReport = nil
            continuation.originalPDFPage = nil
            var pages: [Slide] = []
            for object in divided.continuations {
                var page = continuation
                page.id = UUID()
                page.objects = [object]
                pages.append(page)
            }
            revised.slides.insert(contentsOf: pages, at: index + 1)
        }
        document.deck = revised
    }

    private func moveLayer(_ id: UUID, onto target: UUID) -> Bool {
        guard id != target, let source = slide.objects.firstIndex(where: { $0.id == id && $0.isCourseFooter != true }),
              let destination = slide.objects.firstIndex(where: { $0.id == target && $0.isCourseFooter != true }) else { return false }
        document.deck.slides[index].objects.move(fromOffsets: IndexSet(integer: source),
                                                   toOffset: destination > source ? destination + 1 : destination)
        return true
    }

    private func restorePDFPage() {
        guard let original = slide.originalPDFPage else { return }
        var changed = deck
        changed.slides[index].background = original.background
        changed.slides[index].objects = original.objects
        changed.slides[index].importReport?.repair = original.previousRepair
        changed.slides[index].originalPDFPage = nil
        do { document.deck = try changed.validated() }
        catch { linkedError = error.localizedDescription }
    }

    private var chapterStarts: [Slide] { directory.chapterStarts(in: deck.slides) }

    private func movePages(_ ids: Set<UUID>, to chapter: UUID) {
        guard !ids.contains(chapter), let range = sectionRange(chapter) else { return }
        var changed = deck
        let section = changed.slides[range.lowerBound].section
        let anchor = changed.slides[range].last(where: { !ids.contains($0.id) })?.id ?? chapter
        var moved = changed.slides.filter { ids.contains($0.id) }
        for index in moved.indices { moved[index].section = section }
        changed.slides.removeAll { ids.contains($0.id) }
        guard let destination = changed.slides.firstIndex(where: { $0.id == anchor }) else { return }
        changed.slides.insert(contentsOf: moved, at: destination + 1)
        document.deck = changed
        search = ""
        slideFilter = .all
        selectPages(moved.map(\.id))
    }

    private var canReorderRows: Bool { search.isEmpty && slideFilter == .all && collapsedSections.isEmpty }

    private func beginSidebarRowDrag(_ row: Slide, position: Int, at location: CGPoint) {
        guard canReorderRows else { return }
        let currentSelected = selectedPages.isEmpty ? [slide.id] : selectedPages
        let moving = currentSelected.contains(row.id) ? currentSelected : [row.id]
        let preview = ThumbnailMemoryCache.shared.cachedImage(forSlideID: row.id)
        pageDragSession.begin(
            primaryID: row.id,
            movingIDs: moving,
            previewImage: preview,
            pageNumber: position + 1,
            pageTitle: row.title,
            initialLocationInViewport: location,
            cards: sidebarCards,
            pageNumberLookup: { id in
                directory.position(id, in: document.deck.slides).map { $0 + 1 }
            },
            onCommit: { movingIDs, primaryID, targetID, after in
                commitSidebarReorder(moving: movingIDs, primary: primaryID, target: targetID, after: after)
            }
        )
    }

    private func commitSidebarReorder(moving: Set<UUID>, primary: UUID, target: UUID, after: Bool) {
        var updated = deck
        guard updated.reorderSlidesToSlot(moving, primary: primary, target: target, after: after) else { return }
        let preservedCurrent = slide.id
        let keepSelectionSet = moving.count > 1 || selectedPages.contains(primary)
        document.deck = updated
        slideID = preservedCurrent
        if keepSelectionSet {
            selectedPageIDs = moving
            pageSelectionAnchor = primary
        }
    }

    private func exportTarget(format: UTType, name: String) async -> URL? {
        guard let window = session.editorWindow, !exportBusy, !session.saving else { return nil }
        exportBusy = true
        defer { exportBusy = false }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format]
        panel.nameFieldStringValue = name
        panel.directoryURL = session.currentDocumentURL?.deletingLastPathComponent()
        let response = await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        if response == .OK, let destination = panel.url {
            do { try session.sourcePackage?.validateDestination(destination) }
            catch { linkedError = error.localizedDescription; return nil }
            return destination
        }
        return nil
    }

    private func exportSelected(_ ids: Set<UUID>, format: ClassroomExportFormat) {
        let copy = deck.selectingPages(ids)
        guard !copy.slides.isEmpty else { return }
        Task { @MainActor in
            guard let url = await exportTarget(format: format.contentType, name: session.name + "-选中页") else { return }
            writeExport(at: url) {
                switch format {
                case .powerPoint:
                    try PowerPoint.write(copy, to: url)
                    return ClassroomExport.checkPowerPoint(copy, at: url)
                case .projection:
                    try SlideDrawing.pdf(copy, includeBackups: true, to: url)
                    return nil
                }
            }
        }
    }

    private func exportCompatibility(fonts: [String], replacement: String?, flattened: Set<UUID>) async {
        let input = deck
        guard let url = await exportTarget(format: .slidePowerPoint, name: session.name + "-教室兼容副本") else { return }
        writeExport(at: url) {
            let copy = try ClassroomExport.compatibilityCopy(input, sources: fonts, replacement: replacement, flatten: flattened)
            try PowerPoint.write(copy, to: url)
            return ClassroomExport.checkPowerPoint(copy, at: url)
        }
    }

    private func saveHandout(_ data: Data, title: String) async {
        guard let url = await exportTarget(format: .pdf, name: session.name + "-" + title) else { return }
        writeExport(at: url) {
            try data.write(to: url, options: .atomic)
            return nil
        }
    }

    private func writeExport(at url: URL, _ operation: @escaping () throws -> PowerPointAudit?) {
        guard !exportBusy else { return }
        exportBusy = true
        Task { @MainActor in
            defer { exportBusy = false }
            do {
                let report = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try operation()
                }.value
                exportReceipt = .init(url: url, audit: report)
            } catch {
                exportReceipt = .init(url: url, success: false, report: [error.localizedDescription])
            }
        }
    }

    private var notesPanelVisible: Bool { workspaceLayout == .notes || (workspaceLayout == .full && showNotes) }
    private var inspectorPanelVisible: Bool { workspaceLayout == .full && showInspector }

    private func panelWidthBadge(_ width: Double) -> some View {
        Text("\(Int(width.rounded())) 点").font(.caption.monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.regularMaterial, in: .rect(cornerRadius: 4))
            .fixedSize().offset(y: 5).allowsHitTesting(false)
    }

    private var editorStatusBar: some View {
        HStack(spacing: 10) {
            Group {
                if session.saving || exportBusy {
                    ProgressView().controlSize(.small)
                    Text("正在保存或导出…")
                } else if session.isEdited {
                    Label("有未保存的修改", systemImage: "circle.dotted")
                } else if session.fileURL != nil {
                    Label("已保存", systemImage: "checkmark.circle")
                } else {
                    Label("尚未保存", systemImage: "circle.dotted")
                }
            }.accessibilityIdentifier("saving-deck")
            if let receipt = exportReceipt { statusReceipt(receipt) }
            Spacer(minLength: 5)
            Text("第 \(index + 1)/\(deck.slides.count) 页").monospacedDigit()
                .accessibilityIdentifier("status-current-page")
            if !selectedObjects.isEmpty {
                Text(editingID == nil ? "已选 \(selectedObjects.count) 个对象" : "编辑文字")
                    .help(editingID == nil ? "Delete 删除所选对象。" : "Delete 删除文字；Esc 返回选择对象。")
            }
            if workspaceLayout != .notes {
                Divider().frame(height: 15)
                Button("适合窗口") { zoomPercent = nil; canvasPan = .zero }
                    .tint(zoomPercent == nil ? .accentColor : .secondary)
                    .keyboardShortcut("0", modifiers: .command)
                    .help("适合窗口（⌘0，按住空格拖动平移画布）")
                Button("100%") { zoomPercent = 100; canvasPan = .zero }
                    .keyboardShortcut("1", modifiers: .command)
                    .help("100% 实际比例（⌘1）")
                Slider(value: Binding(get: { zoomPercent ?? 100 }, set: { zoomPercent = $0 }), in: 25...400, step: 5)
                    .controlSize(.small).frame(width: 90).accessibilityLabel("画布缩放")
                Text(zoomPercent.map { "\(Int($0.rounded()))%" } ?? "适合").monospacedDigit().frame(width: 40)
            }
        }
        .font(.caption).padding(.horizontal, 12).padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func statusReceipt(_ receipt: ExportReceipt) -> some View {
        HStack(spacing: 5) {
            Image(systemName: receipt.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(receipt.success ? Color.accentColor : Color.orange)
            Text(receipt.success ? receipt.url.lastPathComponent : receipt.report.first ?? "写入未完成")
                .lineLimit(1).help(receipt.url.path).accessibilityIdentifier("export-result")
            if receipt.success {
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([receipt.url]) }
            }
            Button("详情") { detailedReceipt = receipt }
            EditorPanelCloseButton(title: "关闭写入结果", identifier: "close-export-receipt") { exportReceipt = nil }
        }
    }

    private var sidebarContext: some View {
        VStack(alignment: .leading, spacing: 4) {
            let activeChapter: Slide? = {
                guard !finding else { return nil }
                if let id = sidebarVisibleChapter, let pos = directory.position(id, in: deck.slides) {
                    return deck.slides[pos]
                }
                return slide.section.isEmpty ? nil : slide
            }()
            if let chapter = activeChapter, !chapter.section.isEmpty {
                Label(chapter.section, systemImage: "rectangle.split.3x1").lineLimit(1)
            }
            if !finding && slideFilter != .all {
                let filtered = filteredSlides
                HStack(spacing: 4) {
                    Text("\(slideFilter == .all ? "搜索" : slideFilter.rawValue) · \(filtered.count)/\(deck.slides.count) 页").lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        search = ""
                        slideFilter = .all
                        pageToReveal = slide.id
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain).accessibilityLabel("清除搜索和筛选")
                }
                if !filtered.contains(where: { $0.id == slide.id }) { Text("当前页在筛选范围外") }
            }
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
    }

    private func updateSidebarVisibleChapter() {
        guard !finding, !chapterStarts.isEmpty else {
            if sidebarVisibleChapter != nil { sidebarVisibleChapter = nil }
            return
        }
        let topSlideID = sidebarCards.topVisibleCardID() ?? slide.id
        let headerID: UUID? = sectionRange(topSlideID).flatMap { range in
            let header = deck.slides[range.lowerBound]
            return header.section.isEmpty ? nil : header.id
        }
        if sidebarVisibleChapter != headerID {
            sidebarVisibleChapter = headerID
        }
    }

    private var sidebarList: some View {
        ScrollViewReader { scroll in
            // Variable-height search snippets must not invalidate an AppKit outline
            // row while the window is already updating constraints.
            ScrollView(.vertical) {
                LazyVStack(spacing: 8) {
                    ForEach(visibleSlides) { row in
                        DeferredSidebarRow {
                            slideRow(row)
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
            }
            .coordinateSpace(name: "sidebarViewport")
            .accessibilityIdentifier("sidebar-list")
            .onScrollPhaseChange { _, phase in
                if !finding && !chapterStarts.isEmpty && (phase == .idle || phase == .decelerating) {
                    updateSidebarVisibleChapter()
                }
            }
            .overlay { SidebarDragOverlayView(session: pageDragSession) }
            .task(id: pageToReveal) {
                guard let target = pageToReveal else { return }
                await Task.yield()
                guard !Task.isCancelled, pageToReveal == target,
                      filteredSlides.contains(where: { $0.id == target }) else {
                    if !Task.isCancelled, pageToReveal == target { pageToReveal = nil }
                    return
                }
                if !collapsedSections.isEmpty, let range = sectionRange(target) {
                    let header = deck.slides[range.lowerBound].id
                    if header != target, collapsedSections.remove(header) != nil { return }
                }
                scroll.scrollTo(target, anchor: .center)
                pageToReveal = nil
            }
            .onChange(of: collapsedSections) {
                if let target = pageToReveal {
                    scroll.scrollTo(target, anchor: .center)
                    pageToReveal = nil
                }
            }
        }
    }

    private func sectionCount(_ id: UUID) -> String {
        sectionRange(id).map { "\($0.count) 页" } ?? ""
    }

    @ViewBuilder
    private func canvasGuides(_ guide: CanvasSnap, scale: CGFloat) -> some View {
        if let x = guide.x {
            Rectangle().fill(Color.accentColor).frame(width: 1, height: deck.pageCanvas.height * scale)
                .position(x: x * scale, y: deck.pageCanvas.height * scale / 2).allowsHitTesting(false)
            guideLabel(guide.xLabel).position(x: x * scale, y: 15).allowsHitTesting(false)
        }
        if let y = guide.y {
            Rectangle().fill(Color.accentColor).frame(width: deck.pageCanvas.width * scale, height: 1)
                .position(x: deck.pageCanvas.width * scale / 2, y: y * scale).allowsHitTesting(false)
            guideLabel(guide.yLabel).position(x: 45, y: y * scale).allowsHitTesting(false)
        }
        if !guide.xSpacing.isEmpty || !guide.ySpacing.isEmpty {
            Path { path in
                let rulerY = max(7, deck.pageCanvas.height * scale - 24)
                for range in guide.xSpacing {
                    let low = range.lowerBound * scale
                    let high = range.upperBound * scale
                    path.move(to: CGPoint(x: low, y: rulerY))
                    path.addLine(to: CGPoint(x: high, y: rulerY))
                    for x in [low, high] {
                        path.move(to: CGPoint(x: x, y: rulerY - 4))
                        path.addLine(to: CGPoint(x: x, y: rulerY + 4))
                    }
                }
                let rulerX = max(7, deck.pageCanvas.width * scale - 24)
                for range in guide.ySpacing {
                    let low = range.lowerBound * scale
                    let high = range.upperBound * scale
                    path.move(to: CGPoint(x: rulerX, y: low))
                    path.addLine(to: CGPoint(x: rulerX, y: high))
                    for y in [low, high] {
                        path.move(to: CGPoint(x: rulerX - 4, y: y))
                        path.addLine(to: CGPoint(x: rulerX + 4, y: y))
                    }
                }
            }.stroke(Color.accentColor, style: .init(lineWidth: 1.4, dash: [3, 2])).allowsHitTesting(false)
        }
    }

    private func guideLabel(_ title: String?) -> some View {
        Text(title ?? "对齐").font(.caption2.bold())
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(.regularMaterial, in: .rect(cornerRadius: 4)).fixedSize()
    }

    private func locateOnCanvas(_ object: SlideObject) {
        locateTask?.cancel()
        locatedObject = object.id
        locateTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { locatedObject = nil }
        }
    }

}

@MainActor
final class SidebarCards {
    private let views = NSMapTable<NSUUID, NSView>(keyOptions: .strongMemory, valueOptions: .weakMemory)
    private weak var activeScrollView: NSScrollView?

    func register(_ view: NSView, for id: UUID) {
        views.setObject(view, forKey: id as NSUUID)
        if let sv = view.enclosingScrollView {
            activeScrollView = sv
        }
    }

    func scrollView() -> NSScrollView? {
        if let sv = activeScrollView, sv.window != nil {
            return sv
        }
        let enumerator = views.keyEnumerator()
        while let key = enumerator.nextObject() as? NSUUID {
            if let card = views.object(forKey: key),
               card.window != nil,
               let sv = card.enclosingScrollView {
                activeScrollView = sv
                return sv
            }
        }
        return nil
    }

    func visibleCardFramesInScrollViewport() -> (scrollView: NSScrollView, viewportSize: CGSize, cards: [SidebarCardViewportFrame])? {
        guard let scrollView = scrollView(), scrollView.window != nil else { return nil }
        let scrollInWin = scrollView.convert(scrollView.bounds, to: nil)
        let viewportSize = scrollInWin.size
        guard viewportSize.height > 0 else { return nil }
        var frames: [SidebarCardViewportFrame] = []
        var deadKeys: [NSUUID] = []
        let enumerator = views.keyEnumerator()
        while let key = enumerator.nextObject() as? NSUUID {
            guard let card = views.object(forKey: key) else {
                deadKeys.append(key)
                continue
            }
            guard card.window === scrollView.window,
                  !card.isHiddenOrHasHiddenAncestor,
                  card.enclosingScrollView === scrollView,
                  !card.bounds.isEmpty else { continue }
            let cardInWin = card.convert(card.bounds, to: nil)
            let minY = scrollInWin.maxY - cardInWin.maxY
            let maxY = scrollInWin.maxY - cardInWin.minY
            if maxY >= -48 && minY <= viewportSize.height + 48 {
                frames.append(SidebarCardViewportFrame(id: key as UUID, minY: minY, maxY: maxY, width: cardInWin.width))
            }
        }
        for key in deadKeys {
            views.removeObject(forKey: key)
        }
        return (scrollView, viewportSize, frames)
    }

    @discardableResult
    func scrollByPixels(_ deltaDownward: CGFloat) -> Bool {
        guard abs(deltaDownward) > 0.1,
              let scrollView = scrollView(),
              scrollView.window != nil else { return false }
        let clip = scrollView.contentView
        let current = clip.bounds
        var destination = current
        destination.origin.y += clip.isFlipped ? deltaDownward : -deltaDownward
        let constrained = clip.constrainBoundsRect(destination).origin
        guard abs(constrained.y - current.origin.y) > 0.2 else { return false }
        clip.scroll(to: constrained)
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    func topVisibleCardID() -> UUID? {
        var bestID: UUID?
        var bestY = CGFloat.greatestFiniteMagnitude
        var deadKeys: [NSUUID] = []
        let enumerator = views.keyEnumerator()
        while let key = enumerator.nextObject() as? NSUUID {
            guard let card = views.object(forKey: key) else {
                deadKeys.append(key)
                continue
            }
            guard card.window != nil,
                  let scrollView = card.enclosingScrollView,
                  !card.bounds.isEmpty else { continue }
            let clip = scrollView.contentView
            let cardBounds = card.convert(card.bounds, to: clip)
            if cardBounds.maxY >= clip.bounds.minY + 12 && cardBounds.minY < bestY {
                bestY = cardBounds.minY
                bestID = key as UUID
            }
        }
        for key in deadKeys {
            views.removeObject(forKey: key)
        }
        return bestID
    }

    func reveal(_ id: UUID) -> Bool {
        guard let card = views.object(forKey: id as NSUUID),
              let scrollView = card.enclosingScrollView, !card.bounds.isEmpty else { return false }
        let clip = scrollView.contentView
        let cardBounds = card.convert(card.bounds, to: clip)
        let viewport = clip.bounds
        guard cardBounds.minY < viewport.minY || cardBounds.maxY > viewport.maxY else { return true }
        var destination = viewport
        destination.origin.y = cardBounds.midY - viewport.height / 2
        clip.scroll(to: clip.constrainBoundsRect(destination).origin)
        scrollView.reflectScrolledClipView(clip)
        return true
    }
}

private struct SidebarCardPosition: NSViewRepresentable {
    let id: UUID
    let cards: SidebarCards

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier("sidebar-card-" + id.uuidString)
        cards.register(view, for: id)
    }
}

// ScrollViewReader can inspect every child identity on a distant jump.
// Keep each ForEach element a single view and build its card only on demand.
private struct DeferredSidebarRow<Content: View>: View {
    let content: () -> Content
    var body: some View { content() }
}

private struct ReferenceFile: Identifiable {
    var id: URL { url }
    let url: URL
    let selectedSlide: UUID
}

private enum TeachingSheet: String, Identifiable {
    case outline, templates
    var id: Self { self }
}

@Observable
final class ImportProgress {
    let stop = ImportStop()
    var previewAt: Double?
    var nativeShownAt:Double?
    var nativePage:Int?
    var previousSnapshot = false
    var completed = 0
    var total: Int?
    var preview: Data?
    var draftID: UUID?
    var draftNotes = ""
    var draftPage = 1
    var editingDraft = false

    @MainActor func editDraft() {
        guard draftID != nil, !editingDraft else { return }
        editingDraft = true
        defer { editingDraft = false }
        let alert = NSAlert()
        alert.messageText = "第 \(draftPage) 页讲稿"
        alert.informativeText = "课件继续加载。点“应用”后随课件打开，取消打开将放弃本次修改。"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 230))
        scroll.hasVerticalScroller = true
        let editor = NSTextView(frame: scroll.contentView.bounds)
        editor.isRichText = false
        editor.font = .systemFont(ofSize: 16)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.string = draftNotes
        scroll.documentView = editor
        alert.accessoryView = scroll
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = editor
        if alert.runModal() == .alertFirstButtonReturn { draftNotes = editor.string }
    }
    var stage: String { completed == total ? "正在校验" : "正在导入" }
}

extension PowerPoint {
    static func readForEditor(_ url: URL, coverOnly: Bool = false, preferredIndex: Int = 0, firstPage: ((Slide, [UUID: Data], SlideCanvas) -> Void)? = nil,
                              parallelOpen: ImportStop? = nil, imageTime: ((Double) -> Void)? = nil,
                              progress: ((Int, Int) -> Void)? = nil) throws -> ImportedDeck {
        let timingLock = NSLock()
        return try read(url, fontAvailable: { SlideFonts.named($0, size: 12) != nil }, progress: progress, coverOnly: coverOnly, preferredIndex: preferredIndex, firstPage: firstPage, parallelOpen: parallelOpen) { data in
            let start = OpenTiming.now
            defer {
                let elapsed = OpenTiming.now - start
                if let imageTime { timingLock.withLock { imageTime(elapsed) } }
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            if let type = CGImageSourceGetType(source),
               [UTType.png.identifier, UTType.jpeg.identifier].contains(type as String),
               CGImageSourceGetStatus(source) == .statusComplete,
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
               let w = properties[kCGImagePropertyPixelWidth] as? Int,
               let h = properties[kCGImagePropertyPixelHeight] as? Int,
               (1...8192).contains(w), (1...8192).contains(h), w * h <= 32_000_000 {
                return data
            }
            guard let image = PhotoStorage.thumbnail(source) else { return nil }
            return PhotoStorage.png(image)
        }
    }
}

enum PhotoStorage {
    static func pastedImage(from pasteboard: NSPasteboard) -> CGImage? {
        let imageTypes = (pasteboard.types ?? []).filter { UTType($0.rawValue)?.conforms(to: .image) == true }
        let preferred: [NSPasteboard.PasteboardType] = [.png, .tiff]
        for type in preferred + imageTypes.filter({ !preferred.contains($0) }) {
            if let data = pasteboard.data(forType: type),
               let source = CGImageSourceCreateWithData(data as CFData, nil), let image = thumbnail(source) {
                return image
            }
        }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        for case let url as URL in pasteboard.readObjects(forClasses: [NSURL.self], options: options) ?? [] {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = thumbnail(source) {
                return image
            }
        }
        return nil
    }

    static func thumbnail(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ] as CFDictionary)
    }

    static func png(_ image: CGImage) -> Data? {
        guard let data = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

private struct ObjectHitArea: View {
    let object: SlideObject
    let selected: Bool
    var suppressOutline = false
    let isMoving: Bool
    var isDuplicating = false
    let dragOffset: CGSize
    let select: (CGPoint) -> Void
    let edit: (CGPoint) -> Void
    let guide: (CGSize) -> Void
    let move: (CGSize) -> Void
    let cancelDrag: () -> Void
    @GestureState private var dragging = false

    var body: some View {
        Rectangle()
            .fill(.clear)
            .contentShape(Rectangle())
            .overlay {
                if !suppressOutline && (selected || isMoving || dragging) {
                    if isDuplicating && isMoving {
                        Rectangle()
                            .strokeBorder(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .allowsHitTesting(false)
                    }
                    Rectangle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .offset(dragOffset)
                        .allowsHitTesting(false)
                }
            }
            .onTapGesture(count: 2, coordinateSpace: .local, perform: edit)
            .accessibilityHint(
                object.canEditGraphic ? "双击编辑图表与图示" :
                (object.supportsInlineText || object.kind == .table ? "点击或双击编辑文字" : "")
            )
            .onTapGesture(count: 1, coordinateSpace: .local, perform: select)
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("slideCanvas"))
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { guide($0.translation) }
                .onEnded { drag in move(drag.translation) })
            .onChange(of: dragging) {
                if !dragging { cancelDrag() }
            }
            .onDisappear {
                if dragging { cancelDrag() }
            }
            .accessibilityLabel(object.label)
    }
}

private extension Double {
    func clamped(_ range: ClosedRange<Double>) -> Double {
        isFinite ? min(range.upperBound, max(range.lowerBound, self)) : range.lowerBound
    }
}
