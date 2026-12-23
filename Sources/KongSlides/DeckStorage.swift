import CryptoKit
import Foundation

enum LargeMedia {
    // The mapping owns the unlinked copy. Replacing the source cannot alter the deck.
    static func fileBacked(_ bytes: Data) throws -> Data {
        guard bytes.count >= 8 * 1024 * 1024 else { return bytes }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try bytes.write(to: url, options: .withoutOverwriting)
        return try Data(contentsOf: url, options: .alwaysMapped)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// Internal snapshots only. User documents stay portable, single-file JSON.
struct DeckStorage {
    let folder: URL
    private struct Manifest: Codable, Equatable {
        let header: String
        let pages: [String]
        let assets: [String]
        let imageKeys: [UUID: String]?
        let grouped: Bool?
    }
    private var pointer: URL { folder.appendingPathComponent("current") }
    private func path(_ key: String) throws -> URL {
        guard key.utf8.count == 64, key.allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return folder.appendingPathComponent(key)
    }
    private func read(_ key: String) throws -> Data {
        let url = try path(key)
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard LargeMedia.digest(data) == key else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
    private func blobMatchesSize(_ key: String, expectedSize: Int) -> Bool {
        guard let url = try? path(key),
              let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey]),
              values.isSymbolicLink != true,
              values.fileSize == expectedSize else { return false }
        return true
    }
    private func store(_ data: Data) throws -> String {
        let key = LargeMedia.digest(data)
        let url = try path(key)
        let intact = blobMatchesSize(key, expectedSize: data.count) &&
            (try? Data(contentsOf: url, options: .mappedIfSafe)) == data
        if !intact {
            try data.write(to: url, options: .atomic)
        }
        return key
    }

    // Accessed only by the recovery serial queue. Dropped with its document.
    final class Revision: @unchecked Sendable {
        var pages = [UUID: (slide: Slide, key: String, size: Int, assets: [String: Int])]()
        var images = [UUID: (data: Data, key: String)]()
    }

    func write(_ input: Deck, revision: Revision? = nil, groupPages: Bool = false, keepPrevious:Bool = false) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var assets = Set<String>()
        var referenced = [String: Int]()
        encoder.dataEncodingStrategy = .custom { data, target in
            let key = try store(data)
            referenced[key] = data.count
            var value = target.singleValueContainer()
            try value.encode(key)
        }
        var header = try input.validated()
        let slides = header.slides
        header.slides = []
        let next = Revision()
        var imageKeys = [UUID: String]()
        for (id, data) in header.images {
            try Task.checkCancellation()
            let hash: String
            if let previous = revision?.images[id], previous.data == data,
               blobMatchesSize(previous.key, expectedSize: data.count) {
                hash = previous.key
            } else { hash = try store(data) }
            next.images[id] = (data, hash)
            imageKeys[id] = hash
            assets.insert(hash)
        }
        header.images = [:]
        let meta = try store(encoder.encode(header))
        assets.formUnion(referenced.keys)
        var pages = [String]()
        // Immutable PPTX caches do not need one file per slide. Recovery still
        // stores individual pages for incremental writes and old snapshots.
        let grouped = groupPages && revision == nil
        if grouped {
            for start in stride(from: 0, to: slides.count, by: 64) {
                try Task.checkCancellation()
                referenced = [:]
                let end = min(slides.count, start + 64)
                pages.append(try store(encoder.encode(Array(slides[start..<end]))))
                assets.formUnion(referenced.keys)
            }
        } else {
            for page in slides {
                try Task.checkCancellation()
                if let previous = revision?.pages[page.id], previous.slide == page,
                   blobMatchesSize(previous.key, expectedSize: previous.size),
                   previous.assets.allSatisfy({ blobMatchesSize($0.key, expectedSize: $0.value) }) {
                    next.pages[page.id] = previous
                    pages.append(previous.key)
                    assets.formUnion(previous.assets.keys)
                } else {
                    referenced = [:]
                    let encoded = try encoder.encode(page)
                    let key = try store(encoded)
                    next.pages[page.id] = (page, key, encoded.count, referenced)
                    pages.append(key)
                    assets.formUnion(referenced.keys)
                }
            }
        }
        let manifest = Manifest(header: meta, pages: pages, assets: assets.sorted(), imageKeys: imageKeys, grouped: grouped ? true : nil)
        let key = try store(encoder.encode(manifest))
        var previousKeys = Set<String>()
        let backup = folder.appendingPathComponent("previous")
        if keepPrevious {
            for candidate in [pointer,backup] {
                guard let old = try? String(contentsOf:candidate,encoding:.utf8),old != key,
                      let prior = try? JSONDecoder().decode(Manifest.self,from:read(old)),prior != manifest else { continue }
                previousKeys = Set(prior.assets + prior.pages + [prior.header,old])
                if candidate != backup { try Data(old.utf8).write(to:backup,options:.atomic) }
                break
            }
        }
        // Publish only after all referenced files exist. Never mutate a live blob.
        try Data(key.utf8).write(to: pointer, options: .atomic)
        revision?.pages = next.pages
        revision?.images = next.images
        let live = assets.union(pages).union([meta, key]).union(previousKeys)
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !live.contains(name) {
            if let url = try? path(name) { try? fm.removeItem(at: url) }
        }
    }

    func load(previous:Bool = false) throws -> Deck {
        let key = try String(contentsOf: previous ? folder.appendingPathComponent("previous") : pointer, encoding: .utf8)
        let manifest = try JSONDecoder().decode(Manifest.self, from: read(key))
        let decoder = JSONDecoder()
        var dataByKey: [String: Data] = [:]
        decoder.dataDecodingStrategy = .custom { source in
            let name = try source.singleValueContainer().decode(String.self)
            if let data = dataByKey[name] { return data }
            let data = try read(name)
            dataByKey[name] = data
            return data
        }
        var result = try decoder.decode(Deck.self, from: read(manifest.header))
        for (id, hash) in manifest.imageKeys ?? [:] {
            try Task.checkCancellation()
            if let cached = dataByKey[hash] { result.images[id] = cached }
            else {
                let data = try read(hash)
                dataByKey[hash] = data
                result.images[id] = data
            }
        }
        guard !manifest.pages.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        result.slides = []
        for page in manifest.pages {
            try Task.checkCancellation()
            if manifest.grouped == true {
                let batch = try decoder.decode([Slide].self, from: read(page))
                guard (1...64).contains(batch.count) else { throw CocoaError(.fileReadCorruptFile) }
                result.slides.append(contentsOf: batch)
            } else {
                result.slides.append(try decoder.decode(Slide.self, from: read(page)))
            }
        }
        return try result.validated()
    }
}

// Retain up to three recent large PPTX caches. A cache miss or corrupt cache always falls back to import.
enum LastImport {
    static let queue = DispatchQueue(label: "KongSlides.LastImport", qos: .utility)
    private static let root = URL.cachesDirectory.appendingPathComponent("KongSlides/Import-v2")
    static func key(_ url: URL) -> String? {
        guard let stamp = NativeDocumentStamp(at: url), stamp.size <= 6 * 1024 * 1024 * 1024 else { return nil }
        guard let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey, .attributeModificationDateKey]),
              let changed = values.attributeModificationDate else { return nil }
        return LargeMedia.digest(Data("\(url.path)|\(stamp.inode)|\(stamp.modified.timeIntervalSince1970)|\(stamp.size)|\(changed.timeIntervalSince1970)".utf8))
    }
    static func load(_ key: String) -> Deck? {
        let folder = root.appendingPathComponent(key)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("current").path) else { return nil }
        return queue.sync {
            guard let deck = try? DeckStorage(folder: folder).load() else { return nil }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
            return deck
        }
    }
    static func remember(_ deck: Deck, key: String) {
        guard deck.slides.count >= 100 else { return }
        queue.async {
            let fm = FileManager.default
            // Media is stored as content-addressed blobs, outside the page JSON.
            var bytes = deck.images.values.reduce(0) { $0 + $1.count }
            for page in deck.slides {
                for object in page.objects { bytes += object.movie?.bytes.count ?? 0 }
                guard bytes <= 2 * 1024 * 1024 * 1024 else { return }
            }
            guard let space = try? fm.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? NSNumber,
                  space.int64Value >= Int64(bytes) + 2_147_483_648 else { return }
            let folder = root.appendingPathComponent(key)
            do {
                if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
                try DeckStorage(folder: folder).write(deck, groupPages: true)
            } catch { try? fm.removeItem(at: folder); return }
            prune(root: root, keeping: folder)
        }
    }

    static func prune(root: URL, keeping current: URL) {
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let others = entries.filter {
            $0.lastPathComponent != current.lastPathComponent && $0.lastPathComponent.count == 64 &&
            $0.lastPathComponent.allSatisfy { $0.isHexDigit }
        }.sorted {
            func modified(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            return modified($0) > modified($1)
        }
        for stale in others.dropFirst(2) {
            try? fm.removeItem(at: stale)
        }
    }
}
