import AVFoundation
import SwiftUI
import AppKit

final class MoviePlayback: ObservableObject {
    @Published private(set) var player: AVPlayer?
    private(set) var id: UUID?
    private var file: URL?
    private var pending: NSKeyValueObservation?

    private var observer: NSObjectProtocol?
    deinit { stop() }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        pending = nil
        player?.pause()
        player?.cancelPendingPrerolls()
        player?.replaceCurrentItem(with: nil)
        id = nil
        if player != nil { player = nil }
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }

    func prepare(_ object: SlideObject) -> AVPlayer? {
        if id == object.id, let player { return player }
        guard let movie = object.movie else { return nil }
        stop()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(movie.format.rawValue)
        do {
            try movie.bytes.write(to: url, options: .atomic)
            file = url
            id = object.id
            let active = AVPlayer(url: url)
            let clip = object.playbackOptions ?? ClipOptions()
            if let item = active.currentItem {
                if clip.end > 0 { item.forwardPlaybackEndTime = CMTime(seconds:clip.end,preferredTimescale:600) }
                if clip.start > 0 { active.seek(to:CMTime(seconds:clip.start,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) }
                if clip.loop {
                    observer = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object:item, queue:.main) { [weak active] _ in
                        guard let active, active.currentItem != nil else { return }
                        active.seek(to:CMTime(seconds:clip.start,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
                        active.play()
                    }
                }
            }
            player = active
            return player
        } catch {
            NSSound.beep()
            return nil
        }
    }

    func toggle(_ object: SlideObject) {
        guard let player = prepare(object) else { return }
        if player.timeControlStatus != .paused { player.pause(); return }
        let clip = object.playbackOptions ?? ClipOptions()
        if let item = player.currentItem, item.duration.isNumeric,
           item.currentTime().seconds >= clip.limit(item.duration.seconds) - 0.02 || item.currentTime().seconds < clip.start {
            player.seek(to: CMTime(seconds:clip.start,preferredTimescale:600), toleranceBefore:.zero,toleranceAfter:.zero)
        }
        player.play()
    }

    enum Target {
        case fraction(Double), offset(Double)
        func seconds(current: Double, duration: Double) -> Double {
            guard duration.isFinite, duration > 0 else { return 0 }
            let target: Double
            switch self {
            case .fraction(let value): target = value * duration
            case .offset(let delta): target = current + delta
            }
            return min(duration, max(0, target))
        }
    }

    func seek(_ object: SlideObject, to target: Target) {
        guard let player = prepare(object), let item = player.currentItem else { return }
        pending = nil
        func move(_ active: AVPlayer) {
            guard let duration = active.currentItem?.duration.seconds, duration.isFinite else { return }
            let clip = object.playbackOptions ?? ClipOptions()
            let seconds = clip.start + target.seconds(current: active.currentTime().seconds-clip.start, duration: clip.limit(duration)-clip.start)
            active.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if item.status == .readyToPlay { move(player); return }
        pending = item.observe(\.status, options: [.initial, .new]) { [weak self, weak player] item, _ in
            guard item.status != .unknown else { return }
            DispatchQueue.main.async {
                guard let self, let player, player === self.player else { return }
                self.pending = nil
                if player.status != .failed { move(player) }
            }
        }
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e10 else { return "0:00.00" }
        let ticks = Int((seconds * 100).rounded(.down))
        return String(format: "%d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100)
    }
}

struct MovieBar: View {
    @ObservedObject var playback: MoviePlayback
    let object: SlideObject
    @State private var volumeOpen = false
    @GestureState private var scrub: Double?
    private var player: AVPlayer? { playback.id == object.id ? playback.player : nil }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 23, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func track(_ duration: Double, _ current: Double) -> some View {
        GeometryReader { box in
            let width = max(1, box.size.width)
            let ratio = scrub ?? (duration > 0 ? min(1, max(0, current / duration)) : 0)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(.black.opacity(0.25)))
                RoundedRectangle(cornerRadius: 3).fill(Color.accentColor)
                    .frame(width: width * ratio)
                Capsule().fill(Color(white: 0.28)).frame(width: 4)
                    .offset(x: max(0, width - 4) * ratio)
            }
            .frame(height: 17).frame(height: 30)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($scrub) { value, state, _ in
                    state = min(1, max(0, value.location.x / width))
                }
                .onEnded { playback.seek(object, to: .fraction($0.location.x / width)) })
        }
        .frame(minWidth: 32, maxWidth: .infinity, maxHeight: 30)
        .accessibilityElement().accessibilityLabel("视频进度")
        .accessibilityValue(MoviePlayback.clock(current))
        .accessibilityAdjustableAction { direction in
            playback.seek(object, to: .offset(direction == .increment ? 5 : -5))
        }
    }

    private func row(_ width: CGFloat) -> some View {
        let active = player
        let playing = (active?.timeControlStatus ?? .paused) != .paused
        let length = active?.currentItem?.duration.seconds ?? 0
        let clip = object.playbackOptions ?? ClipOptions()
        let duration = length.isFinite ? max(0, clip.limit(length)-clip.start) : 0
        let time = active?.currentTime().seconds ?? 0
        let current = time.isFinite ? max(0, time-clip.start) : 0
        let muted = active?.isMuted == true || active?.volume == 0
        return HStack(spacing: 4) {
            button(playing ? "pause.fill" : "play.fill", playing ? "暂停" : "播放") {
                playback.toggle(object)
            }.accessibilityIdentifier("movie-play-pause")
            track(duration, current)
            if width >= 255 {
                button("backward.end.fill", "后退 5 秒") { playback.seek(object, to: .offset(-5)) }
                button("forward.end.fill", "前进 5 秒") { playback.seek(object, to: .offset(5)) }
            }
            if width >= 180 {
                Text(MoviePlayback.clock(scrub.map { $0 * duration } ?? current))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .lineLimit(1).fixedSize().help("总时长 " + MoviePlayback.clock(duration))
            }
            button(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", "音量") {
                if playback.prepare(object) != nil { volumeOpen.toggle() }
            }
            .popover(isPresented: $volumeOpen) {
                HStack {
                    Button(player?.isMuted == true ? "取消静音" : "静音") {
                        player?.isMuted.toggle()
                    }
                    Slider(value: Binding<Double>(get: { Double(player?.volume ?? 1) }, set: {
                        player?.isMuted = false
                        player?.volume = Float($0)
                    }), in: 0...1).frame(width: 120).accessibilityLabel("音量")
                }.padding(12)
            }
        }
        .padding(.horizontal, 6).frame(width: width, height: 34)
        .foregroundStyle(Color(white: 0.19))
        .background(LinearGradient(colors: [.white, Color(white: 0.91)], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.black.opacity(0.25)))
    }

    var body: some View {
        GeometryReader { box in
            if player == nil { row(box.size.width) }
            else {
                TimelineView(.periodic(from: .now, by: 0.05)) { _ in row(box.size.width) }
            }
        }.frame(height: 34).environment(\.colorScheme, .light)
    }
}

struct MovieSurface: View {
    @ObservedObject var playback: MoviePlayback
    let object: SlideObject
    let scale: CGFloat
    let canvas: CGSize
    let editing: Bool

    var body: some View {
        let width = CGFloat(object.width) * scale
        let height = CGFloat(object.height) * scale
        let x = object.frame.midX * scale
        let y = object.frame.midY * scale
        let bottom = object.frame.maxY * scale
        let barWidth: CGFloat = min(max(110, canvas.width - 8), max(272, width - 8))
        let margin: CGFloat = barWidth * 0.5 + 4
        let barX: CGFloat = min(canvas.width - margin, max(margin, x))
        let barY: CGFloat = bottom + 44 <= canvas.height ? bottom + 23 : max(19, min(canvas.height - 19, bottom - 24))
        ZStack(alignment: .topLeading) {
            if playback.id == object.id, object.movie?.format.audio != true, let player = playback.player {
                ProjectionPlayerView(player: player).frame(width: width, height: height)
                    .allowsHitTesting(false).position(x: x, y: y)
            }
            if !editing {
                Button { playback.toggle(object) } label: {
                    ZStack {
                        Color.clear
                        if playback.id != object.id {
                            Image(systemName: "play.circle.fill").font(.largeTitle)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("播放或暂停 " + object.label)
                    .frame(width: width, height: height).position(x: x, y: y)
            }
            MovieBar(playback: playback, object: object)
                .frame(width: barWidth).position(x: barX, y: barY)
        }.frame(width: canvas.width, height: canvas.height)
    }
}
