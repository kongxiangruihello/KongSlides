import AVFoundation
import Combine
import class AVKit.AVPlayerView
import AppKit
import SwiftUI

struct PresentationDisplays: Equatable {
    let projection: UInt32
    let console: UInt32?

    static func resolve(_ available: [UInt32], preferProjection: UInt32?, preferConsole: UInt32?) -> Self? {
        guard let first = available.first else { return nil }
        if available.count == 1 { return Self(projection: first, console: nil) }
        let teacher = available.first { $0 == preferConsole }
            ?? available.first { $0 != preferProjection } ?? first
        let audience = available.first { $0 != teacher && $0 == preferProjection }
            ?? available.first { $0 != teacher } ?? first
        return Self(projection: audience, console: teacher)
    }
}

struct ChapterRehearsal: Identifiable {
    let id: UUID
    let title: String
    let plannedMinutes: Int?
    var seconds = 0.0
}

struct PresentationStroke: Codable, Equatable {
    enum Kind: String, Codable {
        case pen
        case highlighter
    }

    var kind: Kind = .pen
    var points: [CGPoint]
    var color: String
    var width: Double
    var opacity: Double

    static func distanceSquared(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0.000_000_1 else {
            return (p.x - a.x) * (p.x - a.x) + (p.y - a.y) * (p.y - a.y)
        }
        let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        let projX = a.x + t * dx
        let projY = a.y + t * dy
        return (p.x - projX) * (p.x - projX) + (p.y - projY) * (p.y - projY)
    }

    func hits(_ point: CGPoint, radius: CGFloat = 0.024) -> Bool {
        guard !points.isEmpty else { return false }
        let r2 = radius * radius
        if points.count == 1 {
            return Self.distanceSquared(from: point, toSegment: points[0], points[0]) <= r2
        }
        for idx in 0..<(points.count - 1) {
            if Self.distanceSquared(from: point, toSegment: points[idx], points[idx + 1]) <= r2 {
                return true
            }
        }
        return false
    }
}

enum PresentationInkTool: String, CaseIterable {
    case pen = "画笔"
    case highlighter = "荧光笔"
    case eraser = "橡皮擦"

    static let penColors: [(name: String, hex: String)] = [
        ("朱红", "D93025"),
        ("宝蓝", "1A73E8"),
        ("翠绿", "188038"),
        ("明橙", "E37400"),
        ("墨黑", "202124"),
        ("纯白", "FFFFFF")
    ]

    static let highlighterColors: [(name: String, hex: String)] = [
        ("荧光黄", "F9AB00"),
        ("荧光绿", "34A853"),
        ("荧光蓝", "4285F4"),
        ("荧光粉", "F06292")
    ]
}

final class PresentationController: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var deck = Deck()
    @Published var buildStep = 0
    @Published var buildSince = Date()
    @Published var mindShows:[UUID:LessonMind] = [:]
    func prepareMaps() {
        var result = [UUID:LessonMind]()
        for item in deck.slides[index].objects where item.teacherOnly != true {
            if let g = item.graphicData, g.kind == .mindMap { result[item.id] = LessonMind(g) }
        }
        mindShows = result
    }
    func updateMaps(_ change:(inout LessonMind)->Void) {
        var next = mindShows
        for key in mindShows.keys { change(&next[key]!) }
        mindShows = next
    }
    @Published var pointerMode = 0
    @Published var focus = CGPoint(x:0.5,y:0.5)
    private var correction: ((UUID,UUID,String,String)->Bool)?
    var builds:Int { deck.slides.indices.contains(index) ? LecturePlan(deck.slides[index]).count : 0 }
    func correct(_ page:UUID,_ id:UUID,_ value:String) -> Bool {
        guard active, dualScreen, deck.slides[index].id == page,
              let i = deck.slides[index].objects.firstIndex(where:{$0.id == id && $0.kind == .text}),
              correction?(page,id,deck.slides[index].objects[i].text,value) == true else { return false }
        deck.slides[index].objects[i].replaceText(with:value)
        buildStep = min(buildStep,builds)
        return true
    }
    @Published private(set) var index = 0
    @Published private(set) var regularReturnIndex: Int?
    @Published private(set) var started = Date()
    @Published private(set) var dualScreen = false
    @Published var showSingleScreenControls = true
    let playback = MoviePlayback()
    let imageCache = SlideImageCache(projecting: true)
    private var playbackUpdates: AnyCancellable?
    var playingID: UUID? { playback.id }
    var player: AVPlayer? { playback.player }

    override init() {
        super.init()
        playbackUpdates = playback.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    var movies: [SlideObject] {
        deck.slides[index].objects.filter { $0.movie != nil && $0.teacherOnly != true }
    }

    func playMovie(_ object: SlideObject) {
        guard !projectionBlanked else { return }
        playback.toggle(object)
    }

    func stopMovie() { playback.stop() }

    @Published var blackScreen = false
    @Published var whiteScreen = false
    @Published var noteIndex = 0
    @Published var discussionEnd: Date?
    @Published var drawingEnabled = false
    @Published var inkTool: PresentationInkTool = .pen
    @Published var penColor = "D93025"
    @Published var highlighterColor = "F9AB00"
    @Published var pageInk: [UUID: [PresentationStroke]] = [:]

    var currentSlideID: UUID? {
        deck.slides.indices.contains(index) ? deck.slides[index].id : nil
    }

    var currentInk: [PresentationStroke] {
        currentSlideID.flatMap { pageInk[$0] } ?? []
    }

    var hasAnyInk: Bool {
        pageInk.values.contains { !$0.isEmpty }
    }

    func selectInkTool(_ tool: PresentationInkTool) {
        pointerMode = 0
        inkTool = tool
        drawingEnabled = true
    }

    func appendInkPoint(_ point: CGPoint, continuing strokeIndex: Int?) -> Int? {
        guard let slideID = currentSlideID else { return nil }
        var strokes = pageInk[slideID] ?? []
        if let strokeIndex, strokes.indices.contains(strokeIndex) {
            strokes[strokeIndex].points.append(point)
            pageInk[slideID] = strokes
            return strokeIndex
        } else {
            let isHighlighter = inkTool == .highlighter
            let newStroke = PresentationStroke(
                kind: isHighlighter ? .highlighter : .pen,
                points: [point],
                color: isHighlighter ? highlighterColor : penColor,
                width: isHighlighter ? 20.0 : 3.8,
                opacity: isHighlighter ? 0.36 : 1.0
            )
            strokes.append(newStroke)
            pageInk[slideID] = strokes
            return strokes.count - 1
        }
    }

    @discardableResult
    func eraseInk(at point: CGPoint, radius: CGFloat = 0.024) -> Bool {
        guard let slideID = currentSlideID, var strokes = pageInk[slideID], !strokes.isEmpty else { return false }
        let before = strokes.count
        strokes.removeAll { $0.hits(point, radius: radius) }
        guard strokes.count != before else { return false }
        pageInk[slideID] = strokes.isEmpty ? nil : strokes
        return true
    }

    @discardableResult
    func undoStroke() -> Bool {
        guard let slideID = currentSlideID, var strokes = pageInk[slideID], !strokes.isEmpty else { return false }
        _ = strokes.popLast()
        pageInk[slideID] = strokes.isEmpty ? nil : strokes
        return true
    }

    func clearCurrentPageInk() {
        guard let slideID = currentSlideID else { return }
        pageInk[slideID] = nil
    }

    func clearAllInk() {
        pageInk.removeAll()
    }

    private(set) var projection: NSWindow?
    private var console: NSWindow?
    private var keyboardMonitor: Any?
    private var preferredProjection: UInt32?
    private var preferredConsole: UInt32?
    private var active = false
    private var rehearsalCompletion: (([ChapterRehearsal]) -> Void)?
    private var inkCompletion: (([UUID: [PresentationStroke]]) -> Void)?
    private var rehearsalPages: [Int] = []
    private var rehearsal: [ChapterRehearsal] = []
    private var chapterStartedAt = 0.0
    private var customPositions: [Int]?
    private var reviewCompletion: ((ClassroomReview) -> Void)?
    private var visited: [Int] = []
    private var showStartIndex = 0

    var notes: [String] {
        let text = deck.slides[index].speakerNotes
        return text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func stepNote(_ change: Int) { noteIndex = min(max(0, notes.count - 1), max(0, noteIndex + change)) }
    func toggleBlack() { blackScreen.toggle(); if blackScreen { stopMovie(); whiteScreen = false } }
    func toggleWhite() { whiteScreen.toggle(); if whiteScreen { stopMovie(); blackScreen = false } }
    var projectionBlanked: Bool { blackScreen || whiteScreen }

    @discardableResult
    func start(deck: Deck, at index: Int, show: ClassroomShow? = nil,
               onCorrection: ((UUID,UUID,String,String)->Bool)? = nil,
               onReview: ((ClassroomReview) -> Void)? = nil,
               onRehearsalFinished: (([ChapterRehearsal]) -> Void)? = nil,
               onInkFinished: (([UUID: [PresentationStroke]]) -> Void)? = nil) -> Bool {
        let route = show.map { $0.positions(in: deck) }
        let first = route.flatMap(\.first) ?? (show == nil ? deck.firstPresentationIndex(at: index) : nil)
        guard let first else { return false }
        stop()
        self.deck = deck
        self.index = first
        prepareMaps()
        correction = onCorrection
        buildStep = 0; buildSince = Date()
        rehearsalCompletion = onRehearsalFinished
        reviewCompletion = onReview
        inkCompletion = onInkFinished
        customPositions = route
        warmPages()
        visited = [first]
        showStartIndex = first
        if onRehearsalFinished != nil || onReview != nil {
            for (position, page) in deck.slides.enumerated() {
                if position == 0 || deck.slides[position - 1].section != page.section {
                    rehearsal.append(.init(id: page.id, title: page.section.isEmpty ? "未命名章节" : page.section,
                                           plannedMinutes: page.plannedChapterMinutes))
                }
                rehearsalPages.append(rehearsal.count - 1)
            }
            chapterStartedAt = ProcessInfo.processInfo.systemUptime
        }
        started = Date()
        active = true
        showSingleScreenControls = true
        preferredConsole = (NSApp.keyWindow?.screen ?? NSScreen.main)?.displayID
        preferredProjection = NSScreen.screens.first { $0.displayID != preferredConsole }?.displayID
        configureDisplays()
        playAutomaticClip()

        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = event.window,
                  window === self.projection || window === self.console else { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "z", !(window.firstResponder is NSTextView) {
                if self.undoStroke() { return nil }
            }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            if event.keyCode == 53 { self.stop(); return nil }
            if window.firstResponder is NSTextView { return event }
            switch event.keyCode {
            case 123, 126, 116: self.step(-1)
            case 124, 125, 121, 49: self.step(1)
            case 115: self.goToBoundary(last: false)
            case 119: self.goToBoundary(last: true)
            case 9:
                if let movie = self.movies.first(where: { $0.id == self.playingID }) ?? self.movies.first {
                    self.playMovie(movie)
                }
            case 15: self.returnToRegularSlide()
            case 11: self.toggleBlack()
            case 13: self.toggleWhite()
            case 33: if self.dualScreen, window === self.console { self.stepNote(-1) }
            case 30: if self.dualScreen, window === self.console { self.stepNote(1) }
            case 35:
                if self.drawingEnabled && self.inkTool == .pen { self.drawingEnabled = false }
                else { self.selectInkTool(.pen) }
            case 4:
                if self.drawingEnabled && self.inkTool == .highlighter { self.drawingEnabled = false }
                else { self.selectInkTool(.highlighter) }
            case 14:
                if self.drawingEnabled && self.inkTool == .eraser { self.drawingEnabled = false }
                else { self.selectInkTool(.eraser) }
            case 8: if !self.dualScreen { self.showSingleScreenControls.toggle() }
            default: return event
            }
            return nil
        }
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        return true
    }

    var bookmarkedIndices: [Int] { deck.slides.indices.filter { deck.slides[$0].bookmarked == true } }

    func visitBookmark(at position: Int) {
        guard bookmarkedIndices.contains(position), index != position else { return }
        let previous = regularReturnIndex ?? index
        go(to: position)
        regularReturnIndex = previous
    }

    var backupIndices: [Int] { deck.slides.indices.filter { deck.slides[$0].isBackup } }

    func sequentialIndex(_ step: Int) -> Int? {
        let current = regularReturnIndex ?? index
        if let customPositions {
            guard let position = customPositions.firstIndex(of: current),
                  customPositions.indices.contains(position + step) else { return nil }
            return customPositions[position + step]
        }
        return deck.presentationIndex(after: current, step: step)
    }

    func step(_ delta: Int) {
        if delta == 1 && buildStep < builds || delta == -1 && buildStep > 0 {
            buildStep += delta
            buildSince = delta < 0 ? .distantPast : Date()
        } else if let next = sequentialIndex(delta) {
            go(to: next)
            if delta < 0 && builds > 0 { buildStep = builds; buildSince = .distantPast }
        }
    }

    func go(to position: Int) {
        guard deck.slides.indices.contains(position) else { return }
        if customPositions.map({ !$0.contains(position) }) ?? deck.slides[position].isBackup {
            if regularReturnIndex == nil { regularReturnIndex = index }
        } else {
            regularReturnIndex = nil
        }
        if index != position {
            stopMovie()
            recordRehearsalElapsed()
            noteIndex = 0
            if !visited.contains(position) { visited.append(position) }
        }
        let changed = index != position
        index = position
        warmPages()
        if changed {
            prepareMaps()
            buildStep = 0; buildSince = Date()
            focus = CGPoint(x:0.5,y:0.5)
            playAutomaticClip()
        }
    }

    private func playAutomaticClip() {
        guard active, !projectionBlanked, let object = movies.first(where: { $0.playbackOptions?.automatic == true }) else { return }
        playMovie(object)
    }

    private func warmPages() {
        imageCache.preload(deck, positions: [index, sequentialIndex(1), sequentialIndex(-1)].compactMap { $0 })
    }

    func returnToRegularSlide() {
        if let regularReturnIndex { go(to: regularReturnIndex) }
    }

    private func goToBoundary(last: Bool) {
        if let customPositions {
            if let target = last ? customPositions.last : customPositions.first { go(to: target) }
            return
        }
        let end = last ? deck.slides.count - 1 : 0
        if let target = deck.firstPresentationIndex(at: end) { go(to: target) }
    }

    func swapScreens() {
        guard dualScreen, let projectionScreen = projection?.screen?.displayID,
              let consoleScreen = console?.screen?.displayID, projectionScreen != consoleScreen else { return }
        preferredProjection = consoleScreen
        preferredConsole = projectionScreen
        configureDisplays()
    }

    private func recordRehearsalElapsed() {
        guard rehearsalPages.indices.contains(index) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        rehearsal[rehearsalPages[index]].seconds += max(0, now - chapterStartedAt)
        chapterStartedAt = now
    }

    func stop() {
        mindShows = [:]
        correction = nil; pointerMode = 0
        stopMovie()
        recordRehearsalElapsed()
        let completion = rehearsalCompletion
        let results = rehearsal
        let onReview = reviewCompletion
        let onInk = inkCompletion
        let collectedInk = active ? pageInk.filter { !$0.value.isEmpty } : [:]
        let route = customPositions ?? deck.slides.indices.filter { $0 >= showStartIndex && !deck.slides[$0].isBackup }
        let visitedSet = Set(visited)
        let summary = active && onReview != nil ? ClassroomReview(
            date: started, lastPage: deck.slides[index].id,
            visited: visited.map { deck.slides[$0].id },
            skipped: route.filter { !visitedSet.contains($0) }.map { deck.slides[$0].id },
            chapters: results.map { .init(id: $0.id, title: $0.title, plannedMinutes: $0.plannedMinutes, seconds: $0.seconds) }
        ) : nil
        rehearsalCompletion = nil
        reviewCompletion = nil
        inkCompletion = nil
        customPositions = nil
        visited = []
        rehearsalPages.removeAll()
        rehearsal.removeAll()
        active = false
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        keyboardMonitor = nil
        NotificationCenter.default.removeObserver(self)
        let windows = [projection, console].compactMap { $0 }
        projection = nil
        console = nil
        dualScreen = false
        regularReturnIndex = nil
        blackScreen = false
        whiteScreen = false
        discussionEnd = nil
        noteIndex = 0
        drawingEnabled = false
        inkTool = .pen
        pageInk.removeAll()
        for window in windows {
            window.delegate = nil
            window.orderOut(nil)
            window.close()
        }
        imageCache.clear()
        index = 0
        deck = Deck()
        completion?(results)
        if let summary { onReview?(summary) }
        if !collectedInk.isEmpty { onInk?(collectedInk) }
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow {
            if projection === closing { projection = nil }
            if console === closing { console = nil }
        }
        stop()
    }

    @objc private func displaysChanged(_ notification: Notification) {
        if active { configureDisplays() }
    }

    private func configureDisplays() {
        // Hide the private window before rearranging either display.
        console?.orderOut(nil)
        let screens = NSScreen.screens
        guard let layout = PresentationDisplays.resolve(screens.compactMap(\.displayID),
                                                         preferProjection: preferredProjection,
                                                         preferConsole: preferredConsole),
              let target = screens.first(where: { $0.displayID == layout.projection }) else {
            projection?.orderOut(nil)
            return
        }
        let teacher = layout.console.flatMap { id in screens.first { $0.displayID == id } }
        dualScreen = teacher != nil
        showSingleScreenControls = teacher == nil

        let projection = self.projection ?? makeProjection(on: target)
        self.projection = projection
        projection.setFrame(target.frame, display: true)
        projection.makeKeyAndOrderFront(nil)
        if let teacher {
            let area = teacher.visibleFrame
            let frame = area.insetBy(dx: min(36, area.width * 0.03), dy: min(36, area.height * 0.03))
            let console = self.console ?? makeConsole(frame: frame, on: teacher)
            self.console = console
            console.setFrame(frame, display: true)
            guard console.screen?.displayID == teacher.displayID,
                  console.screen?.displayID != projection.screen?.displayID else {
                dualScreen = false
                showSingleScreenControls = true
                return
            }
            console.makeKeyAndOrderFront(nil)
        }
    }

    private func makeProjection(on screen: NSScreen) -> NSWindow {
        let window = ProjectionWindow(contentRect: screen.frame, styleMask: [.borderless],
                                      backing: .buffered, defer: false, screen: screen)
        window.contentViewController = NSHostingController(rootView: ProjectionView(session: self))
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.level = .floating
        window.delegate = self
        return window
    }

    private func makeConsole(frame: CGRect, on screen: NSScreen) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false, screen: screen)
        window.contentViewController = NSHostingController(rootView: PresenterView(session: self))
        window.isReleasedWhenClosed = false
        window.title = "KongSlides · 演讲者视图"
        window.delegate = self
        return window
    }
}

private extension NSScreen {
    var displayID: UInt32? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}

private final class ProjectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

// Keep SwiftUI.VideoPlayer out of the projection view's type graph. On some
// systems its AVKit overlay aborts during metadata initialization, even
// while SwiftUI is only displaying the poster.
struct ProjectionPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView(frame: .zero)
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}

private struct MovieOverlay: View {
    @ObservedObject var session: PresentationController

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / session.deck.pageCanvas.width
            ForEach(session.movies) { object in
                MovieSurface(playback: session.playback, object: object, scale: scale,
                             canvas: proxy.size, editing: false)
            }
        }.clipped()
    }
}

private struct ProjectionView: View {
    @ObservedObject var session: PresentationController

    var body: some View {
        ZStack {
            session.whiteScreen ? Color.white : Color.black
            if !session.projectionBlanked {
                LectureFrame(page:session.deck.slides[session.index],images:session.deck.images,canvas:session.deck.pageCanvas,cache:session.imageCache,step:session.buildStep,since:session.buildSince,show:session,projecting:true)
                    .overlay { MovieOverlay(session: session) }
                    .overlay { PresentationInk(session: session, interactive: !session.dualScreen) }
                    .scaleEffect(session.pointerMode == 3 ? 2 : 1,anchor:UnitPoint(x:session.focus.x,y:session.focus.y)).clipped()
                    .overlay { LecturePointer(session:session, interactive:!session.dualScreen) }
                    .id(session.index)
                    .transition((session.deck.slides[session.index].cut ?? .instant).transition)
            }
        }
        .animation(.easeInOut(duration:0.4),value:session.index)
        .ignoresSafeArea()
        .overlay(alignment: session.movies.contains(where: {
            $0.frame.maxY > session.deck.pageCanvas.height * 0.8
        }) ? .top : .bottom) {
            if !session.dualScreen && session.showSingleScreenControls && !session.projectionBlanked {
                VStack(spacing: 8) {
                    if session.drawingEnabled {
                        PresentationInkToolbar(session: session)
                    }
                    HStack(spacing: 14) {
                        Button("上一页") { session.step(-1) }.disabled(session.sequentialIndex(-1) == nil && session.buildStep == 0)
                        Text("\(session.index + 1) / \(session.deck.slides.count)").monospacedDigit()
                        Button("下一页") { session.step(1) }.disabled(session.sequentialIndex(1) == nil && session.buildStep >= session.builds)
                        BackupPageMenu(session: session)
                        ProjectionTools(session: session)
                        Button("隐藏控件") { session.showSingleScreenControls = false }.help("按 C 再显示控件")
                        Button("结束放映", action: session.stop)
                    }
                    .padding(12).background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
                .padding(.vertical, 22)
            }
        }
    }
}

private struct PresenterView: View {
    @ObservedObject var session: PresentationController
    @State private var jump = ""
    @AppStorage("lecture.width") private var width = 0.34
    @AppStorage("lecture.split") private var split = 0.53
    @AppStorage("lecture.font") private var fontSize = 21.0
    @State private var settings = false
    @State private var editing = false
    @State private var showSearch = false
    @State private var discussionMinutes = 5

    private var slide: Slide { session.deck.slides[session.index] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("第 \(session.index + 1) / \(session.deck.slides.count) 页")
                    .font(.headline).monospacedDigit()
                Button("布局") { settings.toggle() }.popover(isPresented:$settings) {
                    VStack {
                        Slider(value:$width,in:0.26...0.58) { Text("预览栏宽度") }
                        Slider(value:$split,in:0.3...0.75) { Text("当前页占比") }
                        Slider(value:$fontSize,in:15...40) { Text("讲稿字号") }
                    }.frame(width:290).padding()
                }
                Button("改字") { editing.toggle() }.popover(isPresented:$editing) {
                    CorrectionForm(session:session,page:slide).id(slide.id)
                }
                Text(slide.section).lineLimit(1).foregroundStyle(.secondary)
                if slide.isBackup { Text("备用页").foregroundStyle(.secondary) }
                Spacer()
                TimelineView(.periodic(from: session.started, by: 1)) { timeline in
                    let elapsed = max(0, Int(timeline.date.timeIntervalSince(session.started)))
                    Text(String(format: "%02d:%02d:%02d", elapsed / 3600, (elapsed / 60) % 60, elapsed % 60))
                        .monospacedDigit().font(.title2)
                }
                Menu("讨论计时") {
                    Picker("时长", selection: $discussionMinutes) {
                        ForEach([1, 2, 3, 5, 10, 15, 20, 30], id: \.self) { minutes in
                            Text("\(minutes) 分钟").tag(minutes)
                        }
                    }
                    Button("开始 \(discussionMinutes) 分钟") {
                        session.discussionEnd = Date().addingTimeInterval(Double(discussionMinutes * 60))
                    }
                    Button("停止计时") { session.discussionEnd = nil }.disabled(session.discussionEnd == nil)
                }
                if let end = session.discussionEnd {
                    TimelineView(.periodic(from: Date(), by: 1)) { time in
                        let seconds = max(0, Int(ceil(end.timeIntervalSince(time.date))))
                        Text(seconds == 0 ? "讨论结束" : String(format: "%02d:%02d", seconds / 60, seconds % 60))
                            .monospacedDigit()
                    }
                }
                TextField("页码", text: $jump).frame(width: 56).onSubmit(go)
                Button("跳页", action: go)
                Button("搜索跳页…") { showSearch = true }
                    .popover(isPresented: $showSearch) { PresenterSearchView(session: session) }
                ProjectionTools(session: session)
                Button("交换屏幕", action: session.swapScreens)
                Button("结束放映", action: session.stop)
            }
            Divider()
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 16) {
                    previewColumn.frame(width: max(200, geometry.size.width * width))
                    Divider()
                    speakerColumn.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 710, minHeight: 490)
    }

    private var previewColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("当前投影 · 第 \(session.index + 1) 页").font(.headline)
            LectureFrame(page:slide,images:session.deck.images,canvas:session.deck.pageCanvas,cache:session.imageCache,step:session.buildStep,since:session.buildSince,show:session)
                .overlay { LecturePointer(session:session, interactive:true) }
                .overlay { PresentationInk(session: session, interactive: true) }
                .frame(maxHeight: 320 * split)
            HStack {
                Button("上一页") { session.step(-1) }.disabled(session.sequentialIndex(-1) == nil && session.buildStep == 0)
                Button("下一页") { session.step(1) }.disabled(session.sequentialIndex(1) == nil && session.buildStep >= session.builds)
                Spacer(minLength: 5)
                BackupPageMenu(session: session)
            }
            if session.drawingEnabled {
                PresentationInkToolbar(session: session)
            }
            if !session.projectionBlanked,
               let movie = session.movies.first(where: { $0.id == session.playingID }) ?? session.movies.first {
                MovieBar(playback: session.playback, object: movie).id(movie.id)
            }
            Text("下一页").font(.headline)
            if let next = session.sequentialIndex(1) {
                SlideSurface(slide: session.deck.slides[next], images: session.deck.images, canvas: session.deck.pageCanvas, imageCache: session.imageCache)
                    .frame(maxHeight: 320 * (1-split))
            } else {
                Text("已到最后一页").foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var speakerColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("逐字讲稿").font(.headline)
                Spacer()
                if !session.notes.isEmpty { Text("\(session.noteIndex + 1)/\(session.notes.count) 段").foregroundStyle(.secondary) }
                Button("上一段 [") { session.stepNote(-1) }.disabled(session.noteIndex == 0)
                Button("下一段 ]") { session.stepNote(1) }.disabled(session.noteIndex + 1 >= session.notes.count)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    if let cue = slide.teachingCue {
                        Text(cue.rawValue).font(.headline).foregroundStyle(Color.accentColor)
                    }
                    if session.notes.isEmpty { Text("本页暂无讲稿").foregroundStyle(.secondary) }
                    ForEach(session.notes.indices, id: \.self) { index in
                        let current = index == session.noteIndex
                        HStack(alignment: .top, spacing: 9) {
                            Rectangle().fill(current ? Color.accentColor : Color.clear).frame(width: 4)
                            Text(session.notes[index]).font(.system(size: fontSize, weight: current ? .semibold : .regular))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                        }
                        .padding(.horizontal, 6)
                        .background(current ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 5))
                        .id(index)
                    }
                }
                .onChange(of: session.noteIndex) { scroll.scrollTo(session.noteIndex, anchor: .center) }
                .id(slide.id)
            }
        }
    }

    private func go() {
        guard let number = SlidePageNumber.parse(jump, pageCount: session.deck.slides.count) else { return }
        session.go(to: number - 1)
        jump = ""
    }
}

private struct BackupPageMenu: View {
    @ObservedObject var session: PresentationController

    var body: some View {
        if !session.bookmarkedIndices.isEmpty {
            Menu("课堂书签") {
                ForEach(session.bookmarkedIndices, id: \.self) { index in
                    Button("第 \(index + 1) 页 · \(session.deck.slides[index].title)") { session.visitBookmark(at: index) }
                }
            }
        }
        if !session.backupIndices.isEmpty {
            Menu("备用页") {
                ForEach(session.backupIndices, id: \.self) { index in
                    Button("第 \(index + 1) 页 · \(session.deck.slides[index].title)") { session.go(to: index) }
                }
            }
        }
        if session.regularReturnIndex != nil {
            Button("返回讲授页", action: session.returnToRegularSlide).help("按 R 返回临时跳转前的位置")
        }
    }
}

private struct ProjectionTools: View {
    @ObservedObject var session: PresentationController

    var body: some View {
        Menu("放映工具") {
            if !session.mindShows.isEmpty {
                Section("思维导图") {
                    Button("只显示中心主题") { session.updateMaps { $0.reset(true) } }
                    Button("聚焦选中分支") { session.updateMaps { $0.zoom() } }
                        .disabled(!session.mindShows.values.contains(where:{$0.selected != nil}))
                    Button("返回全图") { session.updateMaps { $0.focus = nil } }
                    Button("全部展开") { session.updateMaps { $0.reset(false) } }
                }
            }
            ForEach(Array(["关闭指示","激光笔","聚光灯","局部放大"].indices),id:\.self) { n in
                Button(["关闭指示","激光笔","聚光灯","局部放大"][n]) {
                    session.drawingEnabled = false; session.pointerMode = n
                }
            }
            ForEach(session.movies) { item in
                Button((session.playingID == item.id ? "暂停或继续 " : "播放 ") + item.label) {
                    session.playMovie(item)
                }.disabled(session.projectionBlanked)
            }
            if session.player != nil { Button("停止视频", action: session.stopMovie) }
            Button(session.blackScreen ? "恢复投影（B）" : "黑屏（B）", action: session.toggleBlack)
            Button(session.whiteScreen ? "恢复投影（W）" : "白屏（W）", action: session.toggleWhite)
            Section("课堂板书") {
                Button(session.drawingEnabled && session.inkTool == .pen ? "停用画笔（P）" : "画笔（P）") {
                    if session.drawingEnabled && session.inkTool == .pen { session.drawingEnabled = false }
                    else { session.selectInkTool(.pen) }
                }
                Button(session.drawingEnabled && session.inkTool == .highlighter ? "停用荧光笔（H）" : "荧光笔（H）") {
                    if session.drawingEnabled && session.inkTool == .highlighter { session.drawingEnabled = false }
                    else { session.selectInkTool(.highlighter) }
                }
                Button(session.drawingEnabled && session.inkTool == .eraser ? "停用橡皮擦（E）" : "橡皮擦（E）") {
                    if session.drawingEnabled && session.inkTool == .eraser { session.drawingEnabled = false }
                    else { session.selectInkTool(.eraser) }
                }
                Button("撤销上一笔（⌘Z）") { _ = session.undoStroke() }
                    .disabled(session.currentInk.isEmpty)
                Button("清除本页笔迹") { session.clearCurrentPageInk() }
                    .disabled(session.currentInk.isEmpty)
                Button("清除全部板书") { session.clearAllInk() }
                    .disabled(!session.hasAnyInk)
            }
        }
    }
}

private struct PresentationInkToolbar: View {
    @ObservedObject var session: PresentationController

    var body: some View {
        HStack(spacing: 8) {
            ForEach(PresentationInkTool.allCases, id: \.self) { tool in
                let selected = session.drawingEnabled && session.inkTool == tool
                Button(tool.rawValue) { session.selectInkTool(tool) }
                    .buttonStyle(.borderedProminent)
                    .tint(selected ? Color.accentColor : Color.secondary.opacity(0.32))
                    .controlSize(.small)
            }
            if session.inkTool != .eraser {
                let palette = session.inkTool == .highlighter ? PresentationInkTool.highlighterColors : PresentationInkTool.penColors
                let activeHex = session.inkTool == .highlighter ? session.highlighterColor : session.penColor
                HStack(spacing: 5) {
                    ForEach(palette, id: \.hex) { entry in
                        Button {
                            if session.inkTool == .highlighter { session.highlighterColor = entry.hex }
                            else { session.penColor = entry.hex }
                        } label: {
                            Circle()
                                .fill(Color(nsColor: Palette.color(entry.hex)))
                                .frame(width: 15, height: 15)
                                .overlay {
                                    Circle().strokeBorder(activeHex == entry.hex ? Color.primary : Color.secondary.opacity(0.45),
                                                          lineWidth: activeHex == entry.hex ? 2.2 : 0.9)
                                }
                        }
                        .buttonStyle(.plain)
                        .help(entry.name)
                    }
                }
            }
            Divider().frame(height: 16)
            Button("撤销") { _ = session.undoStroke() }
                .controlSize(.small)
                .disabled(session.currentInk.isEmpty)
            Button("清页") { session.clearCurrentPageInk() }
                .controlSize(.small)
                .disabled(session.currentInk.isEmpty)
            Button("收起") { session.drawingEnabled = false }
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
    }
}

private struct PresentationInk: View {
    @ObservedObject var session: PresentationController
    let interactive: Bool
    @GestureState private var drawing = false
    @State private var lastStroke: Int?

    var body: some View {
        Canvas { graphics, size in
            let scale = max(0.25, size.width / max(1, session.deck.pageCanvas.width))
            for stroke in session.currentInk {
                let points = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                guard !points.isEmpty else { continue }
                let color = Color(nsColor: Palette.color(stroke.color)).opacity(stroke.opacity)
                let lineWidth = max(1.2, CGFloat(stroke.width) * scale)
                if points.count == 1 {
                    let dot = CGRect(x: points[0].x - lineWidth / 2, y: points[0].y - lineWidth / 2,
                                     width: lineWidth, height: lineWidth)
                    graphics.fill(Path(ellipseIn: dot), with: .color(color))
                } else {
                    var line = Path()
                    line.addLines(points)
                    graphics.stroke(line, with: .color(color),
                                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .clipped()
        .overlay {
            if interactive && session.drawingEnabled && !session.projectionBlanked {
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .updating($drawing) { _, active, _ in active = true }
                            .onChanged { value in
                                let w = max(1, geometry.size.width)
                                let h = max(1, geometry.size.height)
                                let point = CGPoint(x: min(1, max(0, value.location.x / w)),
                                                    y: min(1, max(0, value.location.y / h)))
                                if session.inkTool == .eraser {
                                    session.eraseInk(at: point)
                                    lastStroke = nil
                                } else {
                                    lastStroke = session.appendInkPoint(point, continuing: lastStroke)
                                }
                            }
                            .onEnded { _ in lastStroke = nil })
                }
            }
        }
        .onChange(of: drawing) { if !drawing { lastStroke = nil } }
        .allowsHitTesting(interactive && session.drawingEnabled && !session.projectionBlanked)
    }
}

private struct PresenterSearchView: View {
    @ObservedObject var session: PresentationController
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var active: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("仅教师可见", systemImage: "lock").font(.headline)
            Text("当前投影第 \(session.index + 1) 页")
                .font(.caption).foregroundStyle(.secondary)
            TextField("章节名称、标题或关键词", text: $query)
            HStack {
                List(filtered, id: \.self, selection: $active) { index in
                    let page = session.deck.slides[index]
                    VStack(alignment:.leading) {
                        Text("\(index + 1)  \(page.section)  \(page.title)")
                        if !query.isEmpty, let hit = SlideSearchHit.first(on:page,query:query) {
                            Text("\(hit.field) · \(hit.before)\(hit.match)\(hit.after)").font(.caption).foregroundStyle(.secondary)
                        }
                    }.tag(index)
                }
                if let active {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("待切换第 \(active + 1) 页").font(.headline)
                        SlideSurface(slide: session.deck.slides[active], images: session.deck.images, canvas: session.deck.pageCanvas, imageCache: session.imageCache)
                    }
                }
            }
            HStack {
                Spacer()
                Button(active.map { "切到第 \($0 + 1) 页" } ?? "选中一页后切换") {
                    if let active { session.go(to: active); dismiss() }
                }.buttonStyle(.borderedProminent).disabled(active == nil)
            }
        }.padding(15).frame(width: 590, height: 330)
         .onChange(of: query) { active = nil }
    }

    private var filtered: [Int] {
        session.deck.slides.indices.filter { query.isEmpty || SlideSearchHit.first(on: session.deck.slides[$0], query: query) != nil }
    }
}

private struct LecturePointer: View {
    @ObservedObject var session: PresentationController
    var interactive:Bool
    var body:some View {
        if session.pointerMode != 0 {
            GeometryReader { g in
                let w = max(1,g.size.width), h = max(1,g.size.height)
                let x = session.focus.x*w, y = session.focus.y*h
                ZStack {
                    Color.clear
                    if session.pointerMode == 2 {
                        Color.black.opacity(0.72)
                        Circle().frame(width:w*0.23,height:w*0.23).position(x:x,y:y).blendMode(.destinationOut)
                    } else if session.pointerMode == 1 || session.dualScreen && interactive {
                        Circle().fill(Color.red).overlay(Circle().stroke(.white)).frame(width:13,height:13).position(x:x,y:y)
                    }
                }.compositingGroup().clipped().contentShape(Rectangle())
                .onContinuousHover { event in
                    if interactive, case .active(let p) = event { session.focus = CGPoint(x:p.x/w,y:p.y/h) }
                }
                .onTapGesture { session.step(1) }
            }.allowsHitTesting(interactive)
        }
    }
}

private struct CorrectionForm:View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var session:PresentationController
    var page:Slide
    @State private var selected:UUID?
    @State private var value = ""
    @State private var failed = false
    var body:some View {
        let items = page.objects.filter { $0.kind == .text && $0.decorationSource == nil && $0.teacherOnly != true }
        VStack(alignment:.leading) {
            Text("仅教师可见 · 应用后同步到投影与原稿").font(.headline)
            Picker("文本框",selection:$selected) {
                Text("请选择").tag(nil as UUID?)
                ForEach(items) { item in Text(String(item.text.prefix(35))).tag(Optional(item.id)) }
            }.onChange(of:selected) { _,id in value = items.first(where:{$0.id == id})?.text ?? ""; failed = false }
            TextEditor(text:$value).font(.body).frame(height:160)
            if failed { Text("原稿或显示器已变更，未应用修改。") }
            HStack {
                Button("取消") { dismiss() }
                Button("应用") {
                    if let selected, session.correct(page.id,selected,value) { dismiss() } else { failed = true }
                }.disabled(selected == nil || !session.dualScreen)
            }
        }.padding().frame(width:410)
    }
}
