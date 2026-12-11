import XCTest
@testable import KongSlides

final class MovieTests: XCTestCase {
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
