import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// List creates tasks only for visible cards. Never serialize the embedded movie
// to build a thumbnail key, since only its poster participates in the drawing.
struct ThumbnailImageToken: Equatable, Sendable {
    let count: Int
    let head: UInt64
    let tail: UInt64

    init(_ data: Data) {
        count = data.count
        head = Self.sample(data, offset: 0)
        tail = Self.sample(data, offset: max(0, data.count - 8))
    }

    static func sample(_ data: Data, offset: Int) -> UInt64 {
        guard !data.isEmpty else { return 0 }
        let clamped = max(0, min(offset, data.count - 1))
        let lower = data.index(data.startIndex, offsetBy: clamped)
        let upper = data.index(lower, offsetBy: min(8, data.count - clamped))
        var value: UInt64 = 0
        for byte in data[lower..<upper] {
            value = (value << 8) | UInt64(byte)
        }
        return value
    }
}

struct PageThumbnail: View, Equatable {
    struct Input: Equatable, @unchecked Sendable {
        var slide: Slide
        let images: [UUID: Data]
        let imageTokens: [UUID: ThumbnailImageToken]
        let canvas: SlideCanvas

        init(_ row: Slide, in deck: Deck) {
            slide = row
            if slide.originalPDFPage != nil { slide.originalPDFPage = nil }
            if slide.importReport != nil { slide.importReport = nil }
            if !slide.speakerNotes.isEmpty { slide.speakerNotes = "" }
            if slide.objects.contains(where: { $0.movie != nil }) {
                for i in slide.objects.indices where slide.objects[i].movie != nil {
                    slide.objects[i].movie = nil
                }
            }
            var used = [UUID: Data]()
            var tokens = [UUID: ThumbnailImageToken]()
            for object in slide.objects {
                if let id = object.imageID, tokens[id] == nil, let data = deck.images[id] {
                    used[id] = data
                    tokens[id] = ThumbnailImageToken(data)
                }
            }
            images = used
            imageTokens = tokens
            canvas = deck.pageCanvas
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.canvas == rhs.canvas && lhs.imageTokens == rhs.imageTokens && lhs.slide == rhs.slide
        }
    }

    let input: Input
    var scrolling: Bool = false
    let cache: SlideImageCache
    @State private var raster: CGImage?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.input == rhs.input && lhs.cache === rhs.cache
    }

    var body: some View {
        let displayed = ThumbnailMemoryCache.shared.matching(input) ?? raster
        Color.white.aspectRatio(input.canvas.width / input.canvas.height, contentMode: .fit)
            .overlay {
                if let displayed {
                    Image(decorative: displayed, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                }
            }
            .task(id: input) {
                if let cached = ThumbnailMemoryCache.shared.matching(input) {
                    raster = cached
                    return
                }
                let rendered = await ThumbnailPipeline.loadImage(input, cache: cache)
                guard !Task.isCancelled, let rendered else { return }
                raster = rendered
            }
    }
}

final class ThumbnailMemoryCache: @unchecked Sendable {
    static let shared = ThumbnailMemoryCache()

    private final class BitmapBox {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private final class SlideBox {
        let slide: Slide
        let canvas: SlideCanvas
        let imageTokens: [UUID: ThumbnailImageToken]
        let image: CGImage

        init(input: PageThumbnail.Input, image: CGImage) {
            self.slide = input.slide
            self.canvas = input.canvas
            self.imageTokens = input.imageTokens
            self.image = image
        }
    }

    private let byDigest = NSCache<NSString, BitmapBox>()
    private let bySlideID = NSCache<NSUUID, SlideBox>()
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    private init() {
        let mb = 1024 * 1024
        byDigest.countLimit = 360
        byDigest.totalCostLimit = 72 * mb
        bySlideID.countLimit = 360
        bySlideID.totalCostLimit = 72 * mb
        pressure.setEventHandler { [weak self] in
            self?.clear()
        }
        pressure.resume()
    }

    func clear() {
        byDigest.removeAllObjects()
        bySlideID.removeAllObjects()
    }

    func cachedImage(forSlideID id: UUID) -> CGImage? {
        bySlideID.object(forKey: id as NSUUID)?.image
    }

    func matching(_ input: PageThumbnail.Input) -> CGImage? {
        guard let box = bySlideID.object(forKey: input.slide.id as NSUUID),
              box.canvas == input.canvas,
              box.imageTokens == input.imageTokens,
              box.slide == input.slide else {
            return nil
        }
        return box.image
    }

    func image(forDigest key: String) -> CGImage? {
        byDigest.object(forKey: key as NSString)?.image
    }

    func store(_ image: CGImage, digest: String, input: PageThumbnail.Input) {
        let cost = max(1, image.bytesPerRow * image.height)
        byDigest.setObject(BitmapBox(image), forKey: digest as NSString, cost: cost)
        bySlideID.setObject(SlideBox(input: input, image: image), forKey: input.slide.id as NSUUID, cost: cost)
    }
}

private final class ImageDigestCache: @unchecked Sendable {
    static let shared = ImageDigestCache()

    private struct Entry {
        let token: ThumbnailImageToken
        let digest: String
    }

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]

    func digest(for id: UUID, data: Data?) -> String {
        guard let data else { return "-" }
        let token = ThumbnailImageToken(data)
        if let hit = lock.withLock({ () -> String? in
            guard let existing = entries[id], existing.token == token else { return nil }
            return existing.digest
        }) {
            return hit
        }
        let computed = LargeMedia.digest(data)
        lock.withLock {
            if entries.count >= 2048 { entries.removeAll(keepingCapacity: true) }
            entries[id] = Entry(token: token, digest: computed)
        }
        return computed
    }
}

private actor ThumbnailRenderLimiter {
    private let limit: Int
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(limit: Int = 4) {
        self.limit = limit
    }

    func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if active < limit {
            active += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else if active < limit {
                    active += 1
                    continuation.resume(returning: true)
                } else {
                    waiters.append((waiterID, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(waiterID) }
        }
    }

    private func cancel(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        active = max(0, active - 1)
    }
}

private actor ThumbnailDiskBookkeeper {
    static let shared = ThumbnailDiskBookkeeper()
    private var writes = 0

    func persist(_ image: CGImage, to url: URL, root: URL) {
        guard let png = ThumbnailPipeline.encodePNG(image) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? png.write(to: url, options: .atomic)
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
    }
}

enum ThumbnailPipeline {
    private static let root = URL.cachesDirectory.appendingPathComponent("KongSlides/Cards-v2")
    private static let limiter = ThumbnailRenderLimiter(limit: 4)
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    nonisolated static func loadImage(_ input: PageThumbnail.Input, cache: SlideImageCache) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let hit = ThumbnailMemoryCache.shared.matching(input) {
            return hit
        }
        guard let digest = cacheKey(for: input) else { return nil }
        if let hit = ThumbnailMemoryCache.shared.image(forDigest: digest) {
            ThumbnailMemoryCache.shared.store(hit, digest: digest, input: input)
            return hit
        }
        let url = root.appendingPathComponent(digest)
        if let cached = try? Data(contentsOf: url), cached.starts(with: [137, 80, 78, 71]),
           let decoded = decodeBitmap(from: cached) {
            ThumbnailMemoryCache.shared.store(decoded, digest: digest, input: input)
            return decoded
        }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { return nil }
        guard !Task.isCancelled else { return nil }
        guard await limiter.acquire() else { return nil }
        defer { Task { await limiter.release() } }
        guard !Task.isCancelled else { return nil }
        if let hit = ThumbnailMemoryCache.shared.image(forDigest: digest) {
            ThumbnailMemoryCache.shared.store(hit, digest: digest, input: input)
            return hit
        }
        guard let rendered = renderCGImage(input.slide, images: input.images, canvas: input.canvas,
                                           longEdge: 384, cache: cache) else { return nil }
        ThumbnailMemoryCache.shared.store(rendered, digest: digest, input: input)
        Task.detached(priority: .background) {
            await ThumbnailDiskBookkeeper.shared.persist(rendered, to: url, root: root)
        }
        return rendered
    }

    nonisolated private static func cacheKey(for input: PageThumbnail.Input) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var page = input.slide
        page.id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        var hashes = [String]()
        hashes.reserveCapacity(page.objects.count)
        for i in page.objects.indices {
            page.objects[i].id = page.id
            page.objects[i].groupID = nil
            if let id = page.objects[i].imageID {
                hashes.append(ImageDigestCache.shared.digest(for: id, data: input.images[id]))
                page.objects[i].imageID = nil
            }
        }
        guard var key = try? encoder.encode(page) else { return nil }
        key.append(contentsOf: "\(input.canvas.width):\(input.canvas.height):\(hashes.joined())".utf8)
        if let rules = UserDefaults.standard.dictionary(forKey: "KongSlides.fontSubstitutions.v1") as? [String: String],
           let bytes = try? encoder.encode(rules) {
            key.append(bytes)
        }
        return LargeMedia.digest(key)
    }

    nonisolated private static func renderCGImage(_ slide: Slide, images: [UUID: Data], canvas: SlideCanvas,
                                                  longEdge: Double, cache: SlideImageCache) -> CGImage? {
        let scale = longEdge / max(canvas.width, canvas.height)
        let width = max(1, Int(canvas.width * scale))
        let height = max(1, Int(canvas.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: bitmapInfo) else { return nil }
        context.scaleBy(x: scale, y: scale)
        SlideDrawing.draw(slide, images: images, in: context, canvas: canvas, cachedPicture: { data, id in
            cache.picture(data, id: id, thumbnail: true)
        })
        return context.makeImage()
    }

    nonisolated private static func decodeBitmap(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let raw = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = raw.width
        let height = raw.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: bitmapInfo) else { return raw }
        context.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? raw
    }

    nonisolated fileprivate static func encodePNG(_ image: CGImage) -> Data? {
        guard let buffer = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return buffer as Data
    }
}
