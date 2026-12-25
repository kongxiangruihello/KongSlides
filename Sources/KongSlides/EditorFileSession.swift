import AppKit
import Observation
import UniformTypeIdentifiers

struct NativeDocumentStamp: Equatable, Sendable {
    let modified: Date
    let size: UInt64
    let inode: UInt64

    init?(at url: URL) {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
              let modified = info[.modificationDate] as? Date,
              let size = (info[.size] as? NSNumber)?.uint64Value,
              let inode = (info[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        self.modified = modified
        self.size = size
        self.inode = inode
    }
}

private struct OpenedDeck {
    let deck: Deck
    var stamp: NativeDocumentStamp? = nil
    var imagePreparation = 0.0
    var cacheHit = false
    var nativeStats:NativeReadStats? = nil
}

private enum NativeDocumentChanged: LocalizedError {
    case externalModification

    var errorDescription: String? { "文件已被其他应用或同步服务修改。请重新打开，或把当前课件另存为副本。" }
}

enum DeckSaveFormat {
    case native, powerPoint

    var title: String {
        switch self {
        case .native: "KongSlides 课件（.kongslides）"
        case .powerPoint: "PowerPoint 演示文稿（.pptx）"
        }
    }

    var contentType: UTType { self == .native ? .kongSlides : .slidePowerPoint }
}

@MainActor @Observable
final class EditorFileSession {
    enum Screen: Equatable { case splash, home, editor }

    private(set) var screen: Screen = .home
    private(set) var hasDocument = false
    private(set) var sourceURL: URL?
    private(set) var homeLibrary = HomeLibrary()
    var favoriteURLs: [URL] { homeLibrary.favorites.map(\.url) }
    var recentURLs: [URL] { homeLibrary.recent.map { URL(fileURLWithPath: $0) } }
    private(set) var document = SlidesDocument()
    private(set) var fileURL: URL?
    private(set) var identity = UUID()
    private(set) var activePageID: UUID?
    private(set) var opening = false
    private(set) var saving = false
    private(set) var openTiming: OpenTiming?
    private(set) var progress = ImportProgress()
    var error: String?
    var exportReceipt: ExportReceipt?
    var findText = ""
    var findRequest = UUID()
    var findDirection = 0
    var pageJumpRequest = UUID()
    var pasteRequest = UUID()
    var pastePlainRequest = UUID()
    var cutRequest = UUID()
    var copyRequest = UUID()
    var findReplaceRequest = UUID()
    enum TextFormatAction: Equatable {
        case bold, italic, underline, strikethrough, superscript, subscriptText
        case largerSize, smallerSize, clearFormatting
        case bulletList, numberedList
        case alignLeft, alignCenter, alignRight, alignJustified
        case alignTop, alignMiddle, alignBottom
        case autoFitGrow, autoFitShrink, autoFitNone
        case increaseIndent, decreaseIndent
        case copyFormat, pasteFormat, autoFitHeight
    }
    struct TextFormatRequest: Equatable {
        let id = UUID()
        let action: TextFormatAction
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }
    var textFormatRequest: TextFormatRequest?
    enum EditCoalesceKey: Equatable {
        case typing(objectID: UUID, cellID: String? = nil)
    }
    private struct ArmedTypingStroke {
        let key: EditCoalesceKey
        let typedUnit: UInt16?
        let currentLength: Int
        let timestamp: Double
    }
    private struct ActiveTypingGroup {
        let key: EditCoalesceKey
        var lastTimestamp: Double
        var lastLength: Int
        var deleting: Bool
        var breakOnNext: Bool
    }
    @ObservationIgnored private var armedTyping: ArmedTypingStroke?
    @ObservationIgnored private var activeTypingGroup: ActiveTypingGroup?
    enum HomeAction { case preflight, rehearsal, classroomPackage, presentCurrent }
    struct HomeActionRequest: Equatable {
        let id = UUID()
        let action: HomeAction
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }
    var homeAction: HomeActionRequest?
    @ObservationIgnored private var workSummary: (slides: [Slide], backups: Int, repairs: Int)?
    @ObservationIgnored private let workplaceIndex = SlideDirectory()
    @ObservationIgnored private var storedPreviewTask: Task<Void, Never>?

    @ObservationIgnored weak var editorWindow: NSWindow?
    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored var statusChanged: (() -> Void)?
    @ObservationIgnored private var savedDeck: Deck?
    @ObservationIgnored private(set) var sourcePackage: SourcePresentation?
    @ObservationIgnored private var reader: Task<OpenedDeck, Error>?
    @ObservationIgnored private var operation: UUID?
    @ObservationIgnored private var savedStamp: NativeDocumentStamp?
    @ObservationIgnored private var saveDialogOpen = false

    @ObservationIgnored private let positions: RecentSlidePositions
    @ObservationIgnored private let favorites: FavoriteDocuments

    init(positions: RecentSlidePositions = .init(), favorites: FavoriteDocuments = .init()) {
        self.positions = positions
        self.favorites = favorites
        homeLibrary = favorites.library
        savedDeck = document.deck
        activePageID = document.deck.slides.first?.id
    }

    var currentDocumentURL: URL? { fileURL ?? sourceURL }

    func beginLaunch() -> Bool {
        guard !opening, !hasDocument, screen == .home else { return false }
        screen = .splash
        statusChanged?()
        return true
    }

    func finishLaunch() {
        if screen == .splash && !opening { showHome() }
    }

    func showHome() {
        refreshRecent()
        if let url = currentDocumentURL { recordWorkplace(url, renderThumbnail: true) }
        screen = .home
        statusChanged?()
    }

    func continueEditing() {
        guard hasDocument else { return }
        screen = .editor
        statusChanged?()
    }

    func refreshRecent() {
        guard favorites.persisted == nil else { return }
        let urls = NSDocumentController.shared.recentDocumentURLs.filter {
            $0.isFileURL && ["ppt", "pptx", "kongslides"].contains($0.pathExtension.lowercased())
        }
        updateLibrary { library in
            for url in urls.reversed() { library.noteOpened(url) }
        }
    }

    func updateLibrary(_ update: (inout HomeLibrary) -> Void) {
        var value = homeLibrary
        update(&value)
        homeLibrary = value
        favorites.save(value)
    }

    func clearRecent() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        updateLibrary { $0.recent = []; $0.prunePreviews() }
    }

    func removeRecent(_ url: URL) {
        updateLibrary { $0.recent.removeAll { $0 == HomeLibrary.path(url) }; $0.prunePreviews() }
    }

    func isFavorite(_ url: URL) -> Bool {
        homeLibrary.favorites.contains { $0.path == HomeLibrary.path(url) }
    }

    func toggleFavorite(_ url: URL) {
        refreshRecent()
        favorites.toggle(url)
        homeLibrary = favorites.library
    }

    func requestHomeAction(_ action: HomeAction) {
        guard hasDocument else { return }
        continueEditing()
        homeAction = HomeActionRequest(action: action)
    }

    func recordPreflight(affectedPages: Int) {
        guard let url = currentDocumentURL else { return }
        let path = HomeLibrary.path(url)
        updateLibrary { $0.previews[path]?.preflightPages = affectedPages }
    }

    private func recordWorkplace(_ url: URL, renderThumbnail: Bool = false) {
        let path = HomeLibrary.path(url)
        let deck = document.deck
        guard let page = workplaceIndex.position(activePageID, in: deck.slides) else { return }
        if workSummary?.slides != deck.slides {
            workSummary = (deck.slides, deck.slides.count(where: \.isBackup), deck.slides.count { slide in
                slide.importReport?.repair == nil && slide.importReport?.diagnostics.contains { $0.impact == .pageUnavailable } == true
            })
        }
        let current = deck.slides[page]
        let previous = homeLibrary.previews[path]
        let summary = HomeLibrary.Preview(title: current.title, section: current.section,
            page: page + 1, pageID: current.id, total: deck.slides.count,
            backups: workSummary?.backups ?? 0,
            pendingRepairs: workSummary?.repairs ?? 0, thumbnailPNG: previous?.pageID == current.id ? previous?.thumbnailPNG : nil,
            coverPNG: previous?.coverPNG,
            preflightPages: previous?.preflightPages)
        if previous != summary || homeLibrary.lastEdited != path {
            updateLibrary { library in
                library.lastEdited = path
                library.previews[path] = summary
                library.prunePreviews()
            }
        }
        if renderThumbnail {
            storedPreviewTask?.cancel()
            let cover = deck.slides[0]
            let imageIDs = Set((current.objects + cover.objects).compactMap(\.imageID))
            var images = [UUID: Data]()
            for id in imageIDs { images[id] = deck.images[id] }
            let selectedImages = images
            let canvas = deck.pageCanvas
            storedPreviewTask = Task {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                let thumbnails = await Task.detached(priority: .utility) {
                    let page = HomeThumbnail.render(current, images: selectedImages, canvas: canvas)
                    let first = current.id == cover.id ? page : HomeThumbnail.render(cover, images: selectedImages, canvas: canvas)
                    return (page, first)
                }.value
                guard !Task.isCancelled, homeLibrary.previews[path]?.pageID == current.id else { return }
                updateLibrary {
                    $0.previews[path]?.thumbnailPNG = thumbnails.0
                    $0.previews[path]?.coverPNG = thumbnails.1
                }
            }
        }
    }

    func rememberPage(_ page: UUID, for editor: UUID) {
        guard editor == identity, workplaceIndex.position(page, in: document.deck.slides) != nil else { return }
        activePageID = page
        if let fileURL { positions.remember(page, for: fileURL) }
        if let url = currentDocumentURL { recordWorkplace(url, renderThumbnail: true) }
    }

    var name: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? document.deck.importedTitle ?? "未命名课件"
    }

    var isEdited: Bool { document.deck != savedDeck }

    private static let boundaryUnits: Set<UInt16> = [
        10, 0x2028, 46, 33, 63, 59, // \n, line-sep, ., !, ?, ;
        0x3002, 0xFF01, 0xFF1F, 0xFF1B // 。！？；
    ]

    func armTypingCoalescing(key: EditCoalesceKey, typedUnit: UInt16?, currentLength: Int,
                             timestamp: Double = OpenTiming.now) {
        armedTyping = ArmedTypingStroke(key: key, typedUnit: typedUnit,
                                        currentLength: currentLength, timestamp: timestamp)
    }

    func breakTypingCoalescing() {
        armedTyping = nil
        activeTypingGroup = nil
    }

    func edit(_ value: SlidesDocument) {
        let stroke = armedTyping
        armedTyping = nil
        guard document.deck != value.deck else { return }
        let previous = document
        var value = value
        value.deck.refreshCourseFooters()
        for index in value.deck.slides.indices where value.deck.slides[index].objects.contains(where: {
            $0.connector?.startAttachment != nil || $0.connector?.endAttachment != nil
        }) {
            if !previous.deck.slides.indices.contains(index) ||
                previous.deck.slides[index].objects != value.deck.slides[index].objects {
                value.deck.slides[index].resolveConnectorAttachments()
            }
        }
        var coalesced = false
        if !undoManager.isUndoing && !undoManager.isRedoing, let stroke {
            if let group = activeTypingGroup,
               group.key == stroke.key,
               !group.breakOnNext,
               stroke.timestamp >= group.lastTimestamp,
               (stroke.timestamp - group.lastTimestamp) <= 0.85 {
                let delta = stroke.currentLength - group.lastLength
                let isDeleting = delta < 0
                if delta != 0 && abs(delta) <= 2 && isDeleting == group.deleting {
                    coalesced = true
                }
            }
            let isBoundary = stroke.typedUnit.map { Self.boundaryUnits.contains($0) } ?? false
            if coalesced {
                activeTypingGroup?.lastTimestamp = stroke.timestamp
                activeTypingGroup?.lastLength = stroke.currentLength
                activeTypingGroup?.breakOnNext = isBoundary
            } else {
                let prevLen = activeTypingGroup?.key == stroke.key ? (activeTypingGroup?.lastLength ?? stroke.currentLength) : stroke.currentLength
                activeTypingGroup = ActiveTypingGroup(
                    key: stroke.key,
                    lastTimestamp: stroke.timestamp,
                    lastLength: stroke.currentLength,
                    deleting: stroke.typedUnit == nil && stroke.currentLength <= prevLen,
                    breakOnNext: isBoundary
                )
            }
        } else {
            activeTypingGroup = nil
        }
        if !coalesced {
            undoManager.registerUndo(withTarget: self) { session in
                MainActor.assumeIsolated {
                    session.breakTypingCoalescing()
                    session.edit(previous)
                }
            }
        }
        document = value
        statusChanged?()
    }

    func chooseFile() {
        finishLaunch()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.kongSlides, .slidePowerPoint] + [UTType(filenameExtension: "ppt")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL, discardEditsToReload: Bool = false, presentAfterOpening: Bool = false) {
        guard !saving, !saveDialogOpen else { return }
        guard url.isFileURL, ["kongslides", "pptx", "ppt"].contains(url.pathExtension.lowercased()) else { return }
        if !discardEditsToReload, let currentDocumentURL,
           FavoriteDocuments.canonical(currentDocumentURL) == FavoriteDocuments.canonical(url) {
            cancelOpening()
            continueEditing()
            updateLibrary { $0.noteOpened(url) }
            if presentAfterOpening { requestHomeAction(.presentCurrent) }
            return
        }
        cancelOpening()
        let request = UUID()
        let requestedAt = OpenTiming.now
        operation = request
        opening = true
        error = nil
        let progress = ImportProgress()
        self.progress = progress
        let stop = progress.stop
        let lastPage = homeLibrary.previews[HomeLibrary.path(url)]
        let preferred = max(1,lastPage?.page ?? 1)-1
        let preferredID = positions.page(for:url) ?? lastPage?.pageID
        let native = url.pathExtension.lowercased() == "kongslides"
        if native,let lastPage,lastPage.pageID == preferredID,let thumb = lastPage.thumbnailPNG {
            progress.nativePage = lastPage.page
            progress.preview = thumb
            progress.previousSnapshot = true
            progress.previewAt = OpenTiming.now
        }
        let work = Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if url.pathExtension.lowercased() == "kongslides" {
                let stamp = NativeDocumentStamp(at: url)
                let opened = try NativeReader.read(url,preferred:preferredID) { slide,images,canvas,number,total in
                    guard !Task.isCancelled,let data = HomeThumbnail.render(slide,images:images,canvas:canvas) else { return }
                    Task { @MainActor in
                        progress.previousSnapshot = false
                        progress.nativePage = number
                        progress.preview = data
                        progress.previewAt = progress.previewAt ?? OpenTiming.now
                    }
                }
                guard stamp == NativeDocumentStamp(at: url) else { throw NativeDocumentChanged.externalModification }
                return OpenedDeck(deck: opened.deck, stamp: stamp,nativeStats:opened.stats)
            }
            let sourceStamp = NativeDocumentStamp(at: url)
            let key = LastImport.key(url)
            if let key, let cached = LastImport.load(key), LastImport.key(url) == key {
                return OpenedDeck(deck: cached, stamp: sourceStamp, cacheHit: true)
            }
            try Task.checkCancellation()
            var imagePreparation = 0.0
            let imported = try PowerPoint.readForEditor(url, preferredIndex: preferred, firstPage: { slide, images, canvas in
                let preview = ClassroomExport.image(slide, images: images, canvas: canvas, longEdge: 1440)
                Task { @MainActor in
                    progress.preview = preview
                    if preview != nil { progress.previewAt = OpenTiming.now }
                    progress.draftID = slide.id
                    progress.draftPage = slide.importReport?.sourcePage ?? 1
                    progress.draftNotes = slide.speakerNotes
                }
            }, parallelOpen: stop, imageTime: { imagePreparation += $0 }) { completed, total in
                guard completed == total || completed % max(1, total / 150) == 0 else { return }
                Task { @MainActor in
                    progress.completed = max(progress.completed, completed)
                    progress.total = total
                }
            }
            try Task.checkCancellation()
            if let key {
                guard LastImport.key(url) == key else { throw NativeDocumentChanged.externalModification }
                LastImport.remember(imported.deck, key: key)
            }
            guard sourceStamp == NativeDocumentStamp(at: url) else { throw NativeDocumentChanged.externalModification }
            return OpenedDeck(deck: imported.deck, stamp: sourceStamp, imagePreparation: imagePreparation)
        }
        reader = work
        Task {
            defer { if operation == request { cancelOpening() } }
            do {
                let opened = try await work.value
                while progress.editingDraft && operation == request { try await Task.sleep(for: .milliseconds(50)) }
                let loadedAt = OpenTiming.now
                guard operation == request, !work.isCancelled else { return }
                let destination = url.pathExtension.lowercased() == "kongslides" ? url : nil
                guard (discardEditsToReload || confirmReplacement()), operation == request, !work.isCancelled else { return }
                install(opened.deck, at: destination, markEdited: false, stamp: opened.stamp, source: url)
                if let id = progress.draftID, let index = opened.deck.slides.firstIndex(where: { $0.id == id }),
                   opened.deck.slides[index].speakerNotes != progress.draftNotes {
                    var updated = document
                    updated.deck.slides[index].speakerNotes = progress.draftNotes
                    edit(updated)
                }
                openTiming = OpenTiming(fileName: url.lastPathComponent, pageCount: opened.deck.slides.count,
                                        requestedAt: requestedAt,
                                        readAndConvert: max(0, loadedAt - requestedAt - opened.imagePreparation),
                                        imagePreparation: opened.imagePreparation, uiInstalledAt: OpenTiming.now,
                                        cacheHit: opened.cacheHit, nativeStats:opened.nativeStats, previewReady: progress.previewAt.map { $0-requestedAt },
                                        previewShown:progress.nativeShownAt.map { $0-requestedAt })
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
                refreshRecent()
                updateLibrary { $0.noteOpened(url) }
                recordWorkplace(url, renderThumbnail: true)
                if presentAfterOpening { requestHomeAction(.presentCurrent) }
            } catch {
                guard operation == request, !work.isCancelled else { return }
                self.error = "无法打开「\(url.lastPathComponent)」。\n\(error.localizedDescription)"
            }
        }
    }

    func recordFirstDraw(for editor: UUID, at time: Double, imageTime: Double) {
        guard editor == identity, let timing = openTiming, timing.firstDraw == nil,
              time >= timing.uiInstalledAt else { return }
        openTiming?.firstDraw = time - timing.uiInstalledAt
        openTiming?.displayImagePreparation = imageTime
        DispatchQueue.main.async { [weak self] in
            guard let self, self.identity == editor else { return }
            self.openTiming?.readyAfterDraw = OpenTiming.now - timing.requestedAt
        }
    }

    func cancelOpening() {
        let wasOpening = opening
        progress.stop.cancel()
        reader?.cancel()
        reader = nil
        operation = nil
        opening = false
        progress = ImportProgress()
        if wasOpening && screen == .splash { showHome() }
    }

    @discardableResult
    func replace(with deck: Deck, at url: URL? = nil, markEdited: Bool = false) -> Bool {
        guard confirmReplacement() else { return false }
        install(deck, at: url, markEdited: markEdited)
        return true
    }

    func newDeck() {
        if replace(with: Deck()) { cancelOpening() }
    }

    func resetAfterClose() {
        cancelOpening()
        install(Deck(), at: nil, markEdited: false, isClosing: true)
    }

    private func install(_ deck: Deck, at url: URL?, markEdited: Bool, stamp: NativeDocumentStamp? = nil,
                         source: URL? = nil, isClosing: Bool = false) {
        storedPreviewTask?.cancel()
        storedPreviewTask = nil
        workSummary = nil
        _ = workplaceIndex.position(nil, in: [])
        breakTypingCoalescing()
        undoManager.removeAllActions()
        findText = ""
        homeAction = nil
        textFormatRequest = nil
        document = SlidesDocument(deck: deck)
        exportReceipt = nil
        fileURL = url
        sourceURL = source
        hasDocument = !isClosing
        screen = isClosing ? .home : .editor
        sourcePackage = nil
        if let source, source.pathExtension.lowercased() == "pptx", let stamp {
            sourcePackage = SourcePresentation(url: source, stamp: stamp, original: deck)
        }
        savedStamp = url.flatMap { stamp ?? NativeDocumentStamp(at: $0) }
        let preview = (url ?? source).flatMap { homeLibrary.previews[HomeLibrary.path($0)] }
        let remembered = url.flatMap { positions.page(for: $0) } ?? preview?.pageID
        let index = max(1, preview?.page ?? 1) - 1
        let fallback = url == nil && deck.slides.indices.contains(index) ? deck.slides[index].id : deck.slides.first?.id
        activePageID = deck.slides.first(where: { $0.id == remembered })?.id ?? fallback
        savedDeck = markEdited ? nil : deck
        openTiming = nil
        error = nil
        identity = UUID()
        statusChanged?()
    }

    @discardableResult
    func save(asCopy: Bool = false) -> Bool {
        guard hasDocument, !saving, !saveDialogOpen, endTextEditing() else { return false }
        let destination: URL
        if let fileURL, !asCopy {
            destination = fileURL
        } else {
            let panel = makeSavePanel()
            saveDialogOpen = true
            let response = panel.runModal()
            saveDialogOpen = false
            guard response == .OK, let url = panel.url else { return false }
            destination = url
        }

        do {
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            if fileURL?.resolvingSymlinksInPath().standardizedFileURL == destination.resolvingSymlinksInPath().standardizedFileURL,
               savedStamp != NativeDocumentStamp(at: destination) {
                if asCopy { throw NativeDocumentChanged.externalModification }
                return resolveSaveConflict(destination)
            }
            saving = true
            defer { saving = false }
            try document.writeNative(to: destination)
            completeSave(to: destination, deck: document.deck, stamp: NativeDocumentStamp(at: destination))
            return true
        } catch {
            self.error = "无法保存「\(destination.lastPathComponent)」。\n\(error.localizedDescription)"
            return false
        }
    }

    func requestSave(asCopy: Bool, in window: NSWindow, format preset: DeckSaveFormat? = nil) async {
        guard hasDocument, !saving, !saveDialogOpen, window.attachedSheet == nil, endTextEditing() else { return }
        let destination: URL
        let format: DeckSaveFormat
        if let fileURL, !asCopy, preset == nil {
            destination = fileURL
            format = .native
        } else {
            if let preset { format = preset }
            else if asCopy {
                guard let choice = await chooseSaveFormat(in: window) else { return }
                format = choice
            } else { format = .native }
            let panel = makeSavePanel(format: format)
            let sameSourceName = sourceURL?.pathExtension.lowercased() == "pptx" &&
                sourceURL?.deletingPathExtension().lastPathComponent == name
            if format == .powerPoint && sameSourceName { panel.nameFieldStringValue = name + " 副本" }
            saveDialogOpen = true
            let response = await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
            saveDialogOpen = false
            guard response == .OK, let url = panel.url else { return }
            destination = url
        }
        do {
            if format == .powerPoint {
                try sourcePackage?.validateDestination(destination)
                let affected = document.deck.slides.enumerated().compactMap { i, slide -> String? in
                    guard slide.importReport?.diagnostics.isEmpty == false else { return nil }
                    return String(i + 1)
                }
                if !affected.isEmpty || sourcePackage != nil {
                    let alert = NSAlert()
                    alert.messageText = "导出前检查"
                    let info = affected.isEmpty ? "" : "有导入提示的页面共 \(affected.count) 页，包括第 \(affected.prefix(8).joined(separator: "、")) 页。\n"
                    alert.informativeText = info + (sourcePackage == nil
                        ? "将按当前画面重建副本。未转换的图表、动画及母版关系可能丢失。"
                        : "优先保留原始部件，包括备注、隐藏内容和外部链接。请确认副本适合分享。")
                    alert.addButton(withTitle: "继续导出")
                    alert.addButton(withTitle: "取消")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
            }
            try await writeRequestedSave(to: destination, format: format)
        } catch let issue as SourcePresentation.Rebuild {
            let alert = NSAlert()
            alert.messageText = "无法完整保留原始部件"
            alert.informativeText = issue.reason + " 按当前画面重建副本可能丢失动画、图表、母版和特殊格式。原件将保持不变。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "重建副本")
            if alert.runModal() == .alertSecondButtonReturn {
                do { try await writeRequestedSave(to: destination, format: .powerPoint, rebuild: true) }
                catch { exportReceipt = .init(url: destination, success: false, report: [error.localizedDescription]) }
            }
        } catch NativeDocumentChanged.externalModification where !asCopy {
            let alert = makeSaveConflictAlert()
            saveDialogOpen = true
            let response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
            saveDialogOpen = false
            if response == .alertFirstButtonReturn { await requestSave(asCopy: true, in: window) }
            if response == .alertThirdButtonReturn { open(destination, discardEditsToReload: true) }
        } catch {
            exportReceipt = .init(url: destination, success: false, report: [error.localizedDescription])
        }
    }

    private func chooseSaveFormat(in window: NSWindow) async -> DeckSaveFormat? {
        let alert = NSAlert()
        alert.messageText = "选择另存为格式"
        alert.addButton(withTitle: DeckSaveFormat.native.title)
        alert.addButton(withTitle: DeckSaveFormat.powerPoint.title)
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        saveDialogOpen = true
        defer { saveDialogOpen = false }
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        switch response {
        case .alertFirstButtonReturn: return .native
        case .alertSecondButtonReturn: return .powerPoint
        default: return nil
        }
    }

    func writeRequestedSave(to destination: URL, format: DeckSaveFormat = .native, rebuild: Bool = false) async throws {
        guard hasDocument, !saving, !saveDialogOpen else { throw CancellationError() }
        saving = true
        defer { saving = false }
        let snapshot = document
        if format == .powerPoint {
            let package = sourcePackage
            try package?.validateDestination(destination)
            let report = try await Task.detached(priority: .userInitiated) {
                let scoped = destination.startAccessingSecurityScopedResource()
                defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
                var message = ""
                if let package, !rebuild {
                    let count = try package.write(snapshot.deck, to: destination)
                    message = "保留源文件包，局部更新了 \(count) 页。"
                } else {
                    try PowerPoint.write(snapshot.deck, to: destination)
                }
                var audit = ClassroomExport.checkPowerPoint(snapshot.deck, at: destination)
                audit.summary = message + audit.summary
                return audit
            }.value
            exportReceipt = .init(url: destination, audit: report)
            self.error = nil
            return
        }
        let original = fileURL
        let expectedStamp = savedStamp
        let stamp = try await Task.detached(priority: .userInitiated) {
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            if original?.resolvingSymlinksInPath().standardizedFileURL == destination.resolvingSymlinksInPath().standardizedFileURL,
               expectedStamp != NativeDocumentStamp(at: destination) {
                throw NativeDocumentChanged.externalModification
            }
            try snapshot.writeNative(to: destination)
            return NativeDocumentStamp(at: destination)
        }.value
        completeSave(to: destination, deck: snapshot.deck, stamp: stamp)
        exportReceipt = .init(url: destination)
    }

    private func makeSavePanel(format: DeckSaveFormat = .native) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = format == .powerPoint ? "另存为 PowerPoint" : "另存为课件"
        panel.prompt = "保存"
        panel.nameFieldLabel = "文件名："
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.showsTagField = false
        panel.nameFieldStringValue = name
        panel.directoryURL = currentDocumentURL?.deletingLastPathComponent()
        return panel
    }

    private func completeSave(to destination: URL, deck: Deck, stamp: NativeDocumentStamp?) {
        breakTypingCoalescing()
        savedStamp = stamp
        fileURL = destination
        savedDeck = deck
        if let page = activePageID { positions.remember(page, for: destination) }
        self.error = nil
        statusChanged?()
        NSDocumentController.shared.noteNewRecentDocumentURL(destination)
        refreshRecent()
        updateLibrary { $0.noteOpened(destination) }
        recordWorkplace(destination, renderThumbnail: true)
    }

    private func resolveSaveConflict(_ url: URL) -> Bool {
        saveDialogOpen = true
        let response = makeSaveConflictAlert().runModal()
        saveDialogOpen = false
        switch response {
        case .alertFirstButtonReturn: return save(asCopy: true)
        case .alertThirdButtonReturn: open(url, discardEditsToReload: true); return false
        default: return false
        }
    }

    private func makeSaveConflictAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "磁盘上的课件已有变化"
        alert.informativeText = "可以把当前修改另存为副本，也可以放弃当前修改并重新载入磁盘版本。"
        alert.addButton(withTitle: "另存为…")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "放弃修改并重新载入")
        return alert
    }

    private func endTextEditing() -> Bool {
        guard let window = NSApp.keyWindow, window.firstResponder is NSTextView else { return true }
        return window.makeFirstResponder(nil)
    }

    func confirmReplacement(saveBeforeClosing: (() -> Void)? = nil) -> Bool {
        guard !saving, !saveDialogOpen, endTextEditing() else { return false }
        guard isEdited else { return true }
        let alert = NSAlert()
        alert.messageText = "要保存对「\(name)」的修改吗？"
        alert.informativeText = "保存后可继续打开其他课件或关闭编辑窗口。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "不保存")
        saveDialogOpen = true
        let response = alert.runModal()
        saveDialogOpen = false
        switch response {
        case .alertFirstButtonReturn:
            if let saveBeforeClosing { saveBeforeClosing(); return false }
            return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
}

extension EditorFileSession {
    func saveBackToPowerPoint(in window: NSWindow) async {
        guard screen == .editor, !opening, !saving, !saveDialogOpen,
              window.attachedSheet == nil, endTextEditing() else { return }
        guard let source = sourcePackage, fileURL == nil else {
            error = "请直接打开原始 PPTX 后使用此命令。其他课件请使用“另存为 PPTX”。"
            return
        }
        guard isEdited else { return }
        let alert = NSAlert()
        alert.messageText = "保存回“" + source.url.lastPathComponent + "”？"
        alert.informativeText = "先核对导出内容并在同一文件夹备份原件。核对失败时不会重建并覆盖原件。"
        alert.addButton(withTitle: "保存并备份")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        saving = true
        defer { saving = false }
        let snapshot = document.deck
        let token = identity
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try source.saveOriginal(snapshot)
            }.value
            guard identity == token else { return }
            sourcePackage = SourcePresentation(url: source.url, stamp: result.0, original: snapshot)
            savedDeck = snapshot
            savedStamp = result.0
            error = nil
            exportReceipt = .init(url: source.url, audit: result.2)
            statusChanged?()
        } catch {
            guard identity == token else { return }
            self.error = error.localizedDescription
        }
    }
}
