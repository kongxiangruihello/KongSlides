import AppKit
import AVKit
import XCTest
@testable import KongSlides

final class MovieTests: XCTestCase {
    func testMovieBarClockAndTargets() {
        XCTAssertEqual(MoviePlayback.clock(.nan), "0:00.00")
        XCTAssertEqual(MoviePlayback.clock(65.375), "1:05.37")
        XCTAssertEqual(MoviePlayback.clock(3600), "60:00.00")
        XCTAssertEqual(MoviePlayback.Target.offset(-5).seconds(current: 2, duration: 10), 0)
        XCTAssertEqual(MoviePlayback.Target.offset(5).seconds(current: 8, duration: 10), 10)
        XCTAssertEqual(MoviePlayback.Target.fraction(0.25).seconds(current: 0, duration: 80), 20)
        XCTAssertEqual(MoviePlayback.Target.fraction(1.5).seconds(current: 0, duration: 80), 80)
    }

    @MainActor
    func testProjectionWithMoviePosterPlaybackAndNavigation() async throws {
        _ = NSApplication.shared
        // Two seconds of silent blue H.264 video, 32 x 32, generated for this test.
        let payload = try XCTUnwrap(Data(base64Encoded: "AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAANhbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAB9AAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAox0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAB9AAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAACAAAAAgAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAfQAABAAAABAAAAAAIEbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAABAAAAAgABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABr21pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAW9zdGJsAAAAv3N0c2QAAAAAAAAAAQAAAK9hdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAACAAIABIAAAASAAAAAAAAAABFUxhdmM2MS4xOS4xMDEgbGlieDI2NAAAAAAAAAAAAAAAGP//AAAANWF2Y0MBZAAK/+EAGGdkAAqs2UlsBEAAAAMAQAAAAwEDxIllgAEABmjr48siwP34+AAAAAAQcGFzcAAAAAEAAAABAAAAFGJ0cnQAAAAAAAABEAAAAAAAAAAYc3R0cwAAAAAAAAABAAAABAAAIAAAAAAUc3RzcwAAAAAAAAABAAAAAQAAAChjdHRzAAAAAAAAAAMAAAABAABAAAAAAAEAAIAAAAAAAgAAIAAAAAAcc3RzYwAAAAAAAAABAAAAAQAAAAQAAAABAAAAJHN0c3oAAAAAAAAAAAAAAAQAAAAfAAAADQAAAAwAAAAMAAAAFHN0Y28AAAAAAAAAAQAAA5EAAABhdWR0YQAAAFltZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAACxpbHN0AAAAJKl0b28AAAAcZGF0YQAAAAEAAAAATGF2ZjYxLjcuMTAzAAAACGZyZWUAAABMbWRhdAAAABtliIQAFf/+7M9+BTcgPIv1lAh0tW5143uhD/8AAAAJQZojbEEv/rXAAAAACEGeQXiCfylhAAAACAGeYmpBLyjg"))
        let poster = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        var deck = Deck()
        let key = UUID()
        deck.images[key] = poster
        let item = SlideObject(kind: .image, imageID: key, movie: SlideMovie(format: .mp4, bytes: payload))
        deck.slides[0].objects = [item]
        deck.slides.append(Slide())
        let session = PresentationController()
        defer { session.stop() }
        XCTAssertTrue(session.start(deck: deck, at: 0))
        let root = try XCTUnwrap(session.projection?.contentView)
        func nativePlayer(_ view: NSView) -> AVPlayerView? {
            if let player = view as? AVPlayerView { return player }
            for child in view.subviews {
                if let found = nativePlayer(child) { return found }
            }
            return nil
        }
        root.layoutSubtreeIfNeeded()
        XCTAssertNil(nativePlayer(root))
        XCTAssertNil(session.player)
        session.playMovie(item)
        let player = try XCTUnwrap(session.player)
        for _ in 0..<200 {
            root.layoutSubtreeIfNeeded()
            if nativePlayer(root)?.player === player && player.currentTime().seconds > 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(nativePlayer(root)?.player === player)
        XCTAssertGreaterThan(player.currentTime().seconds, 0)
        let native = try XCTUnwrap(nativePlayer(root))
        XCTAssertTrue(native.controlsStyle == .none)
        session.playback.toggle(item)
        XCTAssertEqual(player.rate, 0)
        session.playback.seek(item, to: .fraction(0.5))
        for _ in 0..<60 {
            if abs(player.currentTime().seconds - 1) < 0.1 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(player.currentTime().seconds, 1, accuracy: 0.1)
        XCTAssertEqual(player.rate, 0)
        session.step(1)
        XCTAssertEqual(session.index, 1)
        XCTAssertNil(session.player)
        XCTAssertEqual(player.rate, 0)
        session.step(-1)
        session.playMovie(item)
        session.toggleBlack()
        XCTAssertNil(session.player)
        session.toggleBlack()
        session.stop()
        XCTAssertNil(session.projection)
        XCTAssertTrue(session.start(deck: deck, at: 0))
        session.projection?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertNil(session.player)
    }

    func testEmbeddedMovieAndPosterRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = SlideMovie(format: .mp4, bytes: Data("sample video payload".utf8))
        let poster = Data([1, 2, 3])
        let key = UUID()
        var deck = Deck()
        deck.images[key] = poster
        deck.slides[0].objects = [SlideObject(kind: .image, imageID: key, movie: movie)]
        let native = folder.appendingPathComponent("movie.kongslides")
        try SlidesDocument(deck: deck).writeNative(to: native)
        XCTAssertEqual(try SlidesDocument.readNative(native).deck.slides[0].objects.first?.movie, movie)
        let url = folder.appendingPathComponent("movie.pptx")
        try PowerPoint.write(deck, to: url)
        let result = try PowerPoint.read(url, prepareImage: { $0 }).deck
        let item = try XCTUnwrap(result.slides[0].objects.first { $0.movie != nil })
        XCTAssertEqual(item.movie, movie)
        XCTAssertEqual(item.imageID.flatMap { result.images[$0] }, poster)
    }
}
