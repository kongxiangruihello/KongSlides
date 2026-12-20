import Foundation
import XCTest
@testable import KongSlides

final class SourcePresentationTests: XCTestCase {
    func testSourceCopyAndTargetedEdit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("原稿.pptx")
        let copy = root.appendingPathComponent("副本.pptx")
        let deck = Deck(slides: [.titleSlide("孔子", subtitle: "经学"), .titleSlide("荀子", subtitle: "礼论")])
        try PowerPoint.write(deck, to: source)
        let bytes = try Data(contentsOf: source)
        let opened = try PowerPoint.read(source, prepareImage: { $0 }).deck
        let package = SourcePresentation(url: source, stamp: try XCTUnwrap(NativeDocumentStamp(at: source)), original: opened)
        XCTAssertThrowsError(try package.write(opened, to: source))
        XCTAssertEqual(try package.write(opened, to: copy), 0)
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        var changed = opened
        changed.slides[0].objects[0].replaceText(with: "孔子与孟子")
        XCTAssertEqual(try package.write(changed, to: copy), 1)
        let after = try PowerPoint.read(copy, prepareImage: { $0 }).deck
        XCTAssertEqual(after.slides[0].title, "孔子与孟子")
        let input = try XCTUnwrap(PowerPointZipIndex(url: source))
        let output = try XCTUnwrap(PowerPointZipIndex(url: copy))
        for part in ["ppt/slides/slide2.xml", "ppt/presentation.xml", "ppt/slides/_rels/slide1.xml.rels"] {
            XCTAssertEqual(try input.part(part, maximum: 1 << 20, optional: false),
                           try output.part(part, maximum: 1 << 20, optional: false))
        }
        changed.slides[0].objects[0].bold.toggle()
        changed.slides[0].hiddenInShow = true
        XCTAssertEqual(try package.write(changed, to: copy), 1)
        let styled = try PowerPoint.read(copy, prepareImage: { $0 }).deck
        XCTAssertEqual(styled.slides[0].objects.first?.bold, changed.slides[0].objects.first?.bold)
        XCTAssertTrue(styled.slides[0].isBackup)
        changed.slides.reverse()
        XCTAssertEqual(try package.write(changed, to: copy), 2)
        let reordered = try PowerPoint.read(copy, prepareImage: { $0 }).deck
        XCTAssertEqual(reordered.slides.map(\.title), ["荀子", "孔子与孟子"])
        XCTAssertTrue(reordered.slides[1].isBackup)
        let reorderedZip = try XCTUnwrap(PowerPointZipIndex(url: copy))
        for part in ["ppt/slides/slide2.xml", "ppt/_rels/presentation.xml.rels"] {
            XCTAssertEqual(try input.part(part, maximum: 1 << 20, optional: false),
                           try reorderedZip.part(part, maximum: 1 << 20, optional: false))
        }
        changed.slides.removeLast()
        XCTAssertThrowsError(try package.write(changed, to: copy))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }
}

extension SourcePresentationTests {
    func testCancelledCopyAndAliasesProtectBothFiles() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source.pptx")
        let destination = root.appendingPathComponent("existing.pptx")
        try PowerPoint.write(Deck(slides: [.titleSlide("经学", subtitle: "原稿")]), to: source)
        let original = try Data(contentsOf: source)
        let previous = Data("existing file".utf8)
        try previous.write(to: destination)
        let deck = try PowerPoint.read(source, prepareImage: { $0 }).deck
        let package = SourcePresentation(url: source, stamp: try XCTUnwrap(NativeDocumentStamp(at: source)), original: deck)
        let hard = root.appendingPathComponent("hard.pptx")
        let soft = root.appendingPathComponent("soft.pptx")
        try fm.linkItem(at: source, to: hard)
        try fm.createSymbolicLink(at: soft, withDestinationURL: source)
        for alias in [hard, soft] {
            XCTAssertThrowsError(try package.write(deck, to: alias))
        }
        let task = Task<Int, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try package.write(deck, to: destination)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled export replaced an existing file")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: destination), previous)
        XCTAssertEqual(try Data(contentsOf: source), original)
        try Data("external change".utf8).write(to: source, options: .atomic)
        XCTAssertThrowsError(try package.write(deck, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), previous)
    }
}

extension SourcePresentationTests {
    func testSaveOriginalMakesRecoverableBackupAndRefusesStaleSession() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("课程.pptx")
        try PowerPoint.write(Deck(slides: [.titleSlide("孔子", subtitle: "仁")]), to: source)
        let bytes = try Data(contentsOf: source)
        let opened = try PowerPoint.read(source, prepareImage: { $0 }).deck
        let session = SourcePresentation(url: source, stamp: try XCTUnwrap(NativeDocumentStamp(at: source)), original: opened)
        var change = opened
        change.slides[0].objects[0].replaceText(with: "孟子")
        let (stamp, backup, audit) = try session.saveOriginal(change)
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
        XCTAssertTrue(audit.differences.isEmpty)
        XCTAssertEqual(try PowerPoint.read(source, prepareImage: { $0 }).deck.slides[0].title, "孟子")
        let saved = try Data(contentsOf: source)
        XCTAssertThrowsError(try session.saveOriginal(opened))
        let current = SourcePresentation(url: source, stamp: stamp, original: change)
        var unsupported = change
        unsupported.slides.append(.titleSlide("荀子", subtitle: "礼"))
        XCTAssertThrowsError(try current.saveOriginal(unsupported))
        XCTAssertEqual(try Data(contentsOf: source), saved)
        let (_, secondBackup, _) = try current.saveOriginal(opened)
        XCTAssertEqual(try Data(contentsOf: secondBackup), saved)
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
        XCTAssertNotEqual(backup, secondBackup)
    }
}
