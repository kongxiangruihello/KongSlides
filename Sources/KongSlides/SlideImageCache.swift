import CoreGraphics
import Foundation
import ImageIO

/// Small previews and full editor images have independent memory budgets.
final class SlideImageCache: @unchecked Sendable {
    private final class Counter {
        let lock = NSLock()
        private var bytes = 0
        var total:Int { lock.withLock { bytes } }
        func adjust(_ delta:Int) { lock.withLock { bytes += delta } }
    }
    private let counter = Counter()
    var rasterBytes:Int { counter.total }
    private var generation:UInt64 = 0
    private final class Entry {
        let counter:Counter
        let cost:Int
        deinit { counter.adjust(-cost) }
        let data: Data
        let image: CGImage

        init(data: Data, image: CGImage,counter:Counter,cost:Int) {
            self.counter = counter; self.cost = cost; counter.adjust(cost)
            self.data = data
            self.image = image
        }
    }

    private let previews = NSCache<NSUUID, Entry>()
    private let full = NSCache<NSUUID, Entry>()
    // Separate locks prevent an unrelated prefetch from delaying the current page.
    private let locks = (0..<32).map { _ in NSLock() }

    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .global(qos: .utility))
    private let longEdge: Int
    private let pendingLock = NSLock()
    private var pending: Task<Void, Never>?
    private var constrained = false

    init(projecting: Bool = false) {
        longEdge = projecting ? 3840 : 2560
        let mb = 1024 * 1024
        let memory = Int(ProcessInfo.processInfo.physicalMemory / UInt64(mb))
        previews.totalCostLimit = min(48, max(12, memory / 512)) * mb
        previews.countLimit = 180
        full.countLimit = projecting ? 18 : 28
        full.totalCostLimit = min(256, max(64, memory / 128)) * mb
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            let low = !self.pressure.data.contains(.normal)
            self.setPressure(low)
        }
        pressure.resume()
    }

    deinit { pressure.cancel(); pending?.cancel() }

    func setPressure(_ low:Bool) {
        pendingLock.withLock { constrained = low }
        if low { clear() }
    }

    func clear() {
        pendingLock.withLock {
            generation &+= 1
            pending?.cancel(); pending = nil
            previews.removeAllObjects()
            full.removeAllObjects()
        }
    }

    func preload(_ deck: Deck, positions: [Int]) {
        let ids = positions.filter { deck.slides.indices.contains($0) }
            .flatMap { deck.slides[$0].objects.compactMap(\.imageID) }
        var seen = Set<UUID>()
        var assets = [(UUID, Data)]()
        var remaining = 24 * 1024 * 1024
        for id in ids where seen.insert(id).inserted {
            guard let data = deck.images[id], data.count <= remaining else { continue }
            assets.append((id, data))
            remaining -= data.count
            if assets.count == 8 { break }
        }
        let planned = assets
        pendingLock.withLock {
            pending?.cancel()
            guard !constrained, !assets.isEmpty else { pending = nil; return }
            pending = Task.detached(priority: .utility) { [weak self] in
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                for (id, data) in planned {
                    if Task.isCancelled { break }
                    _ = autoreleasepool { self?.picture(data, id: id, thumbnail: false) }
                }
            }
        }
    }

    func picture(_ data: Data, id: UUID, thumbnail: Bool) -> CGImage? {
        let ticket = pendingLock.withLock { generation }
        let cache = thumbnail ? previews : full
        let key = id as NSUUID
        let lock = locks[(thumbnail ? 0 : 16) + (id.hashValue & 15)]
        // A single decode per variant, including concurrently rendered thumbnail rows.
        lock.lock()
        defer { lock.unlock() }
        if let existing = cache.object(forKey: key), existing.data == data { return existing.image }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        let image: CGImage?
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let size = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0,
                       properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let limit = thumbnail ? 384 : longEdge
        if thumbnail || size > limit {
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: limit
            ] as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, options)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, options)
        }
        guard let image else { return nil }
        let (rasterCost, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        let (cost, storageOverflow) = rasterCost.addingReportingOverflow(data.count)
        if !overflow, !storageOverflow, cost <= cache.totalCostLimit {
            pendingLock.withLock {
                guard generation == ticket,!constrained,!Task.isCancelled else { return }
                cache.setObject(Entry(data:data,image:image,counter:counter,cost:rasterCost),forKey:key,cost:cost)
            }
        }
        return image
    }
}
