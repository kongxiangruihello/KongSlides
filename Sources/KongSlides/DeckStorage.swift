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
    private struct Manifest: Codable {
        let header: String
        let pages: [String]
        let assets: [String]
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
    private func store(_ data: Data) throws -> String {
        let key = LargeMedia.digest(data)
        let url = try path(key)
        if !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
        }
        return key
    }

    func write(_ input: Deck) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var assets = Set<String>()
        encoder.dataEncodingStrategy = .custom { data, target in
            let key = try store(data)
            assets.insert(key)
            var value = target.singleValueContainer()
            try value.encode(key)
        }
        var header = try input.validated()
        let slides = header.slides
        header.slides = []
        let meta = try store(encoder.encode(header))
        let pages = try slides.map { page in
            try Task.checkCancellation()
            return try store(encoder.encode(page))
        }
        let manifest = Manifest(header: meta, pages: pages, assets: assets.sorted())
        let key = try store(JSONEncoder().encode(manifest))
        // Publish only after all referenced files exist. Never mutate a live blob.
        try Data(key.utf8).write(to: pointer, options: .atomic)
        let live = assets.union(pages).union([meta, key])
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !live.contains(name) {
            if let url = try? path(name) { try? fm.removeItem(at: url) }
        }
    }

    func load() throws -> Deck {
        let key = try String(contentsOf: pointer, encoding: .utf8)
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
        guard !manifest.pages.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        result.slides = try manifest.pages.map { page in
            try Task.checkCancellation()
            return try decoder.decode(Slide.self, from: read(page))
        }
        return try result.validated()
    }
}

// Retain only the latest large PPTX. A cache miss or corrupt cache always falls back to import.
enum LastImport {
    static let queue = DispatchQueue(label: "KongSlides.LastImport", qos: .utility)
    private static let root = URL.cachesDirectory.appendingPathComponent("KongSlides/Import-v1")
    static func key(_ url: URL) -> String? {
        guard let stamp = NativeDocumentStamp(at: url), stamp.size <= 512 * 1024 * 1024 else { return nil }
        return LargeMedia.digest(Data("\(url.path)|\(stamp.inode)|\(stamp.modified.timeIntervalSince1970)|\(stamp.size)".utf8))
    }
    static func load(_ key: String) -> Deck? {
        let folder = root.appendingPathComponent(key)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("current").path) else { return nil }
        return queue.sync { try? DeckStorage(folder: folder).load() }
    }
    static func remember(_ deck: Deck, key: String) {
        guard deck.slides.count >= 100, deck.images.values.reduce(0, { $0 + $1.count }) <= 256 * 1024 * 1024,
              !deck.slides.contains(where: { $0.objects.contains(where: { $0.movie != nil }) }) else { return }
        queue.async {
            let fm = FileManager.default
            try? fm.removeItem(at: root)
            let folder = root.appendingPathComponent(key)
            try? DeckStorage(folder: folder).write(deck)
        }
    }
}
