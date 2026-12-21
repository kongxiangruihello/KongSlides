import CoreGraphics
import Foundation
import ImageIO

/// Small previews and full editor images have independent memory budgets.
final class SlideImageCache: @unchecked Sendable {
    private var generation:UInt64 = 0
    private struct Entry {
        let data:Data
        let image:CGImage
        let raster:Int
        let cost:Int
        var used:UInt64 = 0
    }
    private final class Pool {
        private let lock = NSLock()
        private var entries = [UUID:Entry]()
        private var clock:UInt64 = 0
        private var bytes = 0
        var totalCostLimit = 0
        var countLimit = 0
        var raster:Int { lock.withLock { entries.values.reduce(0) { $0+$1.raster } } }
        func object(forKey key:UUID) -> Entry? {
            lock.withLock {
                guard entries[key] != nil else { return nil }
                clock &+= 1
                entries[key]?.used = clock
                return entries[key]
            }
        }
        func insert(_ item:Entry,id:UUID) {
            lock.withLock {
                bytes -= entries.removeValue(forKey:id)?.cost ?? 0
                while entries.count >= countLimit || bytes+item.cost > totalCostLimit {
                    guard let key = entries.min(by:{ $0.value.used < $1.value.used })?.key else { break }
                    bytes -= entries.removeValue(forKey:key)?.cost ?? 0
                }
                clock &+= 1; entries[id] = item; entries[id]?.used = clock; bytes += item.cost
            }
        }
        func removeAllObjects() { lock.withLock { entries.removeAll();bytes = 0 } }
    }
    var rasterBytes:Int { previews.raster+full.raster }
    private let previews = Pool()
    private let full = Pool()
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
        let key = id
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
                cache.insert(Entry(data:data,image:image,raster:rasterCost,cost:cost),id:key)
            }
        }
        return image
    }
}
