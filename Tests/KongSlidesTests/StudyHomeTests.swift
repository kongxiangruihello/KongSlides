import AppKit
import SwiftUI
import XCTest
@testable import KongSlides

final class StudyHomeTests: XCTestCase {
    @MainActor
    func testStudyHomeResumeAndPresent() async throws {
        _ = NSApplication.shared
        let suite = "study-home-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = EditorFileSession(positions: RecentSlidePositions(defaults: defaults),
                                        favorites: FavoriteDocuments(defaults: defaults))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("课程.kongslides")
        let deck = Deck(slides: [.titleSlide("开篇", subtitle: ""), .titleSlide("第二节", subtitle: "")])
        try SlidesDocument(deck: deck).writeNative(to: file)
        session.open(file)
        for _ in 0..<400 where session.opening { try await Task.sleep(for: .milliseconds(25)) }
        session.rememberPage(deck.slides[1].id, for: session.identity)
        session.showHome()
        let identity = session.identity
        session.open(file, presentAfterOpening: true)
        XCTAssertEqual(identity, session.identity)
        XCTAssertEqual(session.homeAction?.action, .presentCurrent)
        session.resetAfterClose()
        XCTAssertNil(session.homeAction)
        session.open(file, presentAfterOpening: true)
        for _ in 0..<400 where session.opening { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(session.homeAction?.action, .presentCurrent)
        XCTAssertEqual(session.activePageID, deck.slides[1].id)
        session.resetAfterClose()
        session.open(folder.appendingPathComponent("missing.pptx"), presentAfterOpening: true)
        session.cancelOpening()
        XCTAssertNil(session.homeAction)
        XCTAssertEqual(session.screen, .home)
    }

    @MainActor
    func testStudyHomeWindow() async throws {
        _ = NSApplication.shared
        let suite = "study-preview-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = EditorFileSession(favorites: FavoriteDocuments(defaults: defaults))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = ["课程概论", "经典导读", "文明史", "专题研究"].map { folder.appendingPathComponent($0 + ".pptx") }
        for url in urls { try Data().write(to: url) }
        session.updateLibrary { library in
            library.groups = ["思想史", "经典研究", "博雅通识"].map { HomeLibrary.Group(name: $0) }
            for url in urls.reversed() { library.noteOpened(url) }
            let path = HomeLibrary.path(urls[0])
            library.lastEdited = path
            library.previews[path] = .init(title: "第十二讲　专题研讨", section: "", page: 125, total: 228,
                backups: 0, pendingRepairs: 0, thumbnailPNG: nil)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: KongSlidesHome(session: session))
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        for width in [1280, 1040] {
            if width == 1040 {
                session.updateLibrary {
                    $0.previews[HomeLibrary.path(urls[0])]?.thumbnailPNG = HomeThumbnail.render(.titleSlide("专题研讨", subtitle: "第十二讲"), images: [:], canvas: .widescreen)
                }
            }
            window.setContentSize(NSSize(width: width, height: width == 1280 ? 800 : 660))
            try await Task.sleep(for: .milliseconds(400))
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(Int(view.bounds.width), width)
            if let directory = ProcessInfo.processInfo.environment["STUDY_PREVIEW_DIR"] {
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("Study-\(width).png"))
            }
        }
    }
}
