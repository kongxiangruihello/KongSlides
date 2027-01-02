import AppKit
import Observation
import SwiftUI

struct SidebarCardViewportFrame: Equatable {
    let id: UUID
    let minY: CGFloat
    let maxY: CGFloat
    let width: CGFloat

    var midY: CGFloat { (minY + maxY) * 0.5 }
    var height: CGFloat { maxY - minY }
}

struct SidebarDropSlot: Equatable {
    let targetID: UUID
    let after: Bool
    let indicatorY: CGFloat

    static func resolve(at y: CGFloat, among visibleCards: [SidebarCardViewportFrame]) -> SidebarDropSlot? {
        guard !visibleCards.isEmpty else { return nil }
        let sorted = visibleCards.sorted { $0.minY < $1.minY }
        for index in sorted.indices {
            let card = sorted[index]
            if y < card.midY {
                let indicatorY: CGFloat
                if index == 0 {
                    indicatorY = max(2, card.minY - 4)
                } else {
                    indicatorY = (sorted[index - 1].maxY + card.minY) * 0.5
                }
                return SidebarDropSlot(targetID: card.id, after: false, indicatorY: indicatorY)
            }
        }
        let last = sorted[sorted.count - 1]
        return SidebarDropSlot(targetID: last.id, after: true, indicatorY: last.maxY + 4)
    }
}

@MainActor
@Observable
final class SidebarDragSession {
    private(set) var active = false
    private(set) var primaryID: UUID?
    private(set) var movingIDs: Set<UUID> = []
    private(set) var previewImage: CGImage?
    private(set) var pageNumber: Int = 1
    private(set) var pageTitle: String = ""
    private(set) var cardSize = CGSize(width: 172, height: 97)
    private(set) var cursorInViewport: CGPoint = .zero
    private(set) var dropSlot: SidebarDropSlot?
    private(set) var targetPageNumber: Int?

    @ObservationIgnored private weak var cards: SidebarCards?
    @ObservationIgnored private var pageNumberLookup: ((UUID) -> Int?)?
    @ObservationIgnored private var commitHandler: ((Set<UUID>, UUID, UUID, Bool) -> Void)?
    @ObservationIgnored private var eventMonitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var autoScrollTimer: Timer?
    @ObservationIgnored private var lastEndUptime: TimeInterval = -10

    var recentlyEnded: Bool {
        ProcessInfo.processInfo.systemUptime - lastEndUptime < 0.18
    }

    func isDragging(_ id: UUID) -> Bool {
        active && movingIDs.contains(id)
    }

    static func autoScrollDelta(cursorY: CGFloat, viewportHeight: CGFloat, edgeThreshold: CGFloat = 46) -> CGFloat {
        guard viewportHeight > edgeThreshold * 2 else { return 0 }
        if cursorY < edgeThreshold {
            let depth = min(1.6, max(0, (edgeThreshold - cursorY) / edgeThreshold))
            return -(2.5 + depth * depth * 13.5)
        }
        let bottomStart = viewportHeight - edgeThreshold
        if cursorY > bottomStart {
            let depth = min(1.6, max(0, (cursorY - bottomStart) / edgeThreshold))
            return 2.5 + depth * depth * 13.5
        }
        return 0
    }

    func begin(
        primaryID: UUID,
        movingIDs: Set<UUID>,
        previewImage: CGImage?,
        pageNumber: Int,
        pageTitle: String,
        initialLocationInViewport: CGPoint,
        cards: SidebarCards,
        pageNumberLookup: @escaping (UUID) -> Int?,
        onCommit: @escaping (Set<UUID>, UUID, UUID, Bool) -> Void
    ) {
        guard !active else {
            updateCursor(inViewport: initialLocationInViewport)
            return
        }
        self.active = true
        self.primaryID = primaryID
        self.movingIDs = movingIDs.contains(primaryID) ? movingIDs : [primaryID]
        self.previewImage = previewImage
        self.pageNumber = pageNumber
        self.pageTitle = pageTitle
        self.cards = cards
        self.pageNumberLookup = pageNumberLookup
        self.commitHandler = onCommit
        if let snapshot = cards.visibleCardFramesInScrollViewport() {
            if let matched = snapshot.cards.first(where: { $0.id == primaryID }) ?? snapshot.cards.first {
                let width = max(120, min(280, matched.width))
                let height = max(68, min(168, matched.height))
                self.cardSize = CGSize(width: width, height: height)
            }
        }
        updateCursor(inViewport: initialLocationInViewport)
        installEventTracking()
        startAutoScrollTimer()
    }

    func updateCursor(inViewport point: CGPoint) {
        guard active else { return }
        cursorInViewport = point
        refreshDropSlot()
    }

    func finish() {
        guard active else { return }
        let slot = dropSlot
        let primary = primaryID
        let moving = movingIDs
        let handler = commitHandler
        lastEndUptime = ProcessInfo.processInfo.systemUptime
        teardown()
        if let slot, let primary, !moving.contains(slot.targetID) {
            handler?(moving, primary, slot.targetID, slot.after)
        }
    }

    func cancel() {
        guard active else { return }
        lastEndUptime = ProcessInfo.processInfo.systemUptime
        teardown()
    }

    private func refreshDropSlot() {
        guard active, let cards, let snapshot = cards.visibleCardFramesInScrollViewport() else {
            if dropSlot != nil { dropSlot = nil }
            if targetPageNumber != nil { targetPageNumber = nil }
            return
        }
        let horizontalMargin: CGFloat = 110
        guard cursorInViewport.x >= -horizontalMargin,
              cursorInViewport.x <= snapshot.viewportSize.width + horizontalMargin else {
            if dropSlot != nil { dropSlot = nil }
            if targetPageNumber != nil { targetPageNumber = nil }
            return
        }
        let resolved = SidebarDropSlot.resolve(at: cursorInViewport.y, among: snapshot.cards)
        if dropSlot != resolved {
            dropSlot = resolved
        }
        let nextTargetPage = resolved.flatMap { pageNumberLookup?($0.targetID) }
        if targetPageNumber != nextTargetPage {
            targetPageNumber = nextTargetPage
        }
        if previewImage == nil, let primaryID,
           let cached = ThumbnailMemoryCache.shared.cachedImage(forSlideID: primaryID) {
            previewImage = cached
        }
    }

    private func stepAutoScroll() {
        guard active, let cards, let snapshot = cards.visibleCardFramesInScrollViewport() else { return }
        let horizontalMargin: CGFloat = 110
        guard cursorInViewport.x >= -horizontalMargin,
              cursorInViewport.x <= snapshot.viewportSize.width + horizontalMargin else { return }
        let delta = Self.autoScrollDelta(cursorY: cursorInViewport.y, viewportHeight: snapshot.viewportSize.height)
        guard delta != 0 else { return }
        if cards.scrollByPixels(delta) {
            refreshDropSlot()
        }
    }

    private func installEventTracking() {
        removeEventTracking()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.active else { return event }
                switch event.type {
                case .leftMouseDragged:
                    if let scrollView = self.cards?.scrollView(),
                       event.window === scrollView.window {
                        let scrollInWin = scrollView.convert(scrollView.bounds, to: nil)
                        let loc = event.locationInWindow
                        let point = CGPoint(x: loc.x - scrollInWin.minX, y: scrollInWin.maxY - loc.y)
                        self.updateCursor(inViewport: point)
                    }
                    return event
                case .leftMouseUp:
                    self.finish()
                    return event
                default:
                    return event
                }
            }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: cards?.scrollView()?.window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.cancel()
            }
        }
    }

    private func startAutoScrollTimer() {
        autoScrollTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stepAutoScroll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoScrollTimer = timer
    }

    private func teardown() {
        removeEventTracking()
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        active = false
        primaryID = nil
        movingIDs = []
        previewImage = nil
        dropSlot = nil
        targetPageNumber = nil
        cards = nil
        pageNumberLookup = nil
        commitHandler = nil
    }

    private func removeEventTracking() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}

struct SidebarRowDragModifier: ViewModifier {
    let enabled: Bool
    let rowID: UUID
    let session: SidebarDragSession
    let onStart: (CGPoint) -> Void

    func body(content: Content) -> some View {
        if enabled {
            let dimmed = session.isDragging(rowID)
            content
                .opacity(dimmed ? 0.42 : 1.0)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 5, coordinateSpace: .named("sidebarViewport"))
                        .onChanged { value in
                            if !session.active {
                                onStart(value.location)
                            } else {
                                session.updateCursor(inViewport: value.location)
                            }
                        }
                        .onEnded { _ in
                            if session.active {
                                session.finish()
                            }
                        }
                )
        } else {
            content
        }
    }
}

struct SidebarDragOverlayView: View {
    let session: SidebarDragSession

    var body: some View {
        if session.active {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    if let slot = session.dropSlot {
                        let barY = min(max(4, slot.indicatorY), max(4, geo.size.height - 4))
                        let isNoOpTarget = session.movingIDs.contains(slot.targetID)
                        HStack(spacing: 0) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 7, height: 7)
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(height: 2.5)
                        }
                        .opacity(isNoOpTarget ? 0.38 : 1.0)
                        .padding(.horizontal, 10)
                        .frame(width: geo.size.width)
                        .position(x: geo.size.width * 0.5, y: barY)

                        if !isNoOpTarget, let targetPage = session.targetPageNumber {
                            let pillY = barY < 26 ? barY + 13 : barY - 13
                            Text("移到第 \(targetPage) 页\(slot.after ? "之后" : "之前")")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Color.accentColor, in: Capsule())
                                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                                .position(x: min(max(68, geo.size.width * 0.5), max(68, geo.size.width - 68)), y: pillY)
                        }
                    }

                    ghostCard(in: geo.size)
                }
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func ghostCard(in viewport: CGSize) -> some View {
        let width = min(max(112, session.cardSize.width * 0.88), max(112, viewport.width - 24))
        let thumbHeight = max(58, round(width * 9.0 / 16.0))
        let count = session.movingIDs.count
        let centerY = min(max(28, session.cursorInViewport.y), max(28, viewport.height - 28))

        ZStack(alignment: .topTrailing) {
            if count > 1 {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                    )
                    .frame(width: width, height: thumbHeight + 24)
                    .offset(x: 4, y: 4)
            }

            VStack(alignment: .leading, spacing: 4) {
                Color.white
                    .frame(width: width - 10, height: thumbHeight)
                    .overlay {
                        if let preview = session.previewImage {
                            Image(decorative: preview, scale: 1)
                                .resizable()
                                .interpolation(.medium)
                                .scaledToFit()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
                    )

                HStack(spacing: 5) {
                    Text(String(format: "%02d", session.pageNumber))
                        .font(.caption2.monospacedDigit().bold())
                        .foregroundStyle(Color.accentColor)
                    Text(session.pageTitle)
                        .font(.caption2)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(width: width - 10)
            }
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
            )
            .shadow(color: .black.opacity(0.22), radius: 9, y: 4)

            if count > 1 {
                Text("共 \(count) 页")
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .offset(x: 6, y: -6)
            }
        }
        .opacity(0.92)
        .position(x: viewport.width * 0.5, y: centerY)
    }
}
