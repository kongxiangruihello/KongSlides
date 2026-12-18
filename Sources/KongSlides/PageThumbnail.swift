import AppKit
import SwiftUI

// List creates tasks only for visible cards. Never serialize the embedded movie
// to build a thumbnail key, since only its poster participates in the drawing.
struct PageThumbnail: View, Equatable {
    struct Input: Equatable {
        var slide: Slide
        let images: [UUID: Data]
        let canvas: SlideCanvas

        init(_ row: Slide, in deck: Deck) {
            slide = row
            slide.originalPDFPage = nil
            slide.importReport = nil
            slide.speakerNotes = ""
            for i in slide.objects.indices {
                slide.objects[i].movie = nil
            }
            var used = [UUID: Data]()
            for object in slide.objects {
                if let id = object.imageID { used[id] = deck.images[id] }
            }
            images = used
            canvas = deck.pageCanvas
        }
    }
    let input: Input
    let scrolling: Bool
    let cache: SlideImageCache
    @State private var raster: NSImage?
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scrolling == rhs.scrolling && lhs.input == rhs.input && lhs.cache === rhs.cache
    }

    var body: some View {
        Color.white.aspectRatio(input.canvas.width / input.canvas.height, contentMode: .fit)
            .overlay {
                if let raster { Image(nsImage: raster).resizable().scaledToFit() }
            }
            .onChange(of: input) { raster = nil }
            .task(id: Request(input: input, scrolling: scrolling)) {
                if !scrolling {
                    do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                }
                let bytes = await ThumbnailStore.shared.render(input, cache: cache, cachedOnly: scrolling)
                guard !Task.isCancelled else { return }
                if let bytes { raster = NSImage(data: bytes) }
            }
    }
    private struct Request: Equatable {
        let input: Input
        let scrolling: Bool
    }
}

private actor ThumbnailStore {
    static let shared = ThumbnailStore()
    let root = URL.cachesDirectory.appendingPathComponent("KongSlides/Cards-v2")
    private var writes = 0
    func render(_ input: PageThumbnail.Input, cache: SlideImageCache, cachedOnly: Bool) -> Data? {
        guard !Task.isCancelled else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var page = input.slide
        page.id = UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0))
        var hashes = [String]()
        for i in page.objects.indices {
            page.objects[i].id = page.id
            page.objects[i].groupID = nil
            if let id = page.objects[i].imageID {
                hashes.append(input.images[id].map(LargeMedia.digest) ?? "-")
                page.objects[i].imageID = nil
            }
        }
        guard var key = try? encoder.encode(page) else { return nil }
        key.append(contentsOf: "\(input.canvas.width):\(input.canvas.height):\(hashes.joined())".utf8)
        if let rules = UserDefaults.standard.dictionary(forKey: "KongSlides.fontSubstitutions.v1") as? [String: String],
           let bytes = try? encoder.encode(rules) { key.append(bytes) }
        let url = root.appendingPathComponent(LargeMedia.digest(key))
        if let cached = try? Data(contentsOf: url), cached.starts(with: [137,80,78,71]) { return cached }
        guard !cachedOnly, !Task.isCancelled,
              let bytes = ClassroomExport.image(input.slide, images: input.images, canvas: input.canvas,
                                                longEdge: 384, cache: cache) else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? bytes.write(to: url, options: .atomic)
        writes += 1
        if writes == 1 || writes % 128 == 0 {
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
            let files = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
            var total = 0
            let records = files.compactMap { file -> (URL, Date, Int)? in
                guard let info = try? file.resourceValues(forKeys: keys) else { return nil }
                return (file, info.contentModificationDate ?? .distantPast, info.fileSize ?? 0)
            }
            for item in records.sorted(by: { $0.1 > $1.1 }) {
                total += item.2
                if total > 128 * 1024 * 1024 { try? fm.removeItem(at: item.0) }
            }
        }
        return bytes
    }
}
