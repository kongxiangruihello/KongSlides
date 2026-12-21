import Foundation
import Darwin

// Keep the existing Codable representation. Large media are encoded in
// multiples of three bytes, so padding occurs only at the end of each value.
enum NativeWriter {
    static func write(_ deck: Deck, to destination: URL) throws {
        let initial = NativeDocumentStamp(at: destination)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var parts = [Data]()
        let marker = "KongSlides-\(UUID().uuidString)-"
        encoder.dataEncodingStrategy = .custom { data, target in
            var value = target.singleValueContainer()
            try value.encode(marker + String(parts.count))
            parts.append(data)
        }
        let json = try encoder.encode(deck)
        if parts.isEmpty && initial == nil {
            try Task.checkCancellation()
            try json.write(to: destination, options: .atomic)
            NativeReader.rememberTextPages(json,at:destination)
            return
        }
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent("document")
        // APFS copy-on-write: the original remains untouched until the final swap.
        let cloned = initial != nil &&
            (try? destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map {
                $0.isRegularFile == true && $0.isSymbolicLink == false
            } == true && clonefile(destination.path, temporary.path, 0) == 0
        if !cloned { try Data().write(to: temporary, options: .withoutOverwriting) }
        let file = try FileHandle(forUpdating: temporary)
        var offsets = [Range<Int>]()
        var indexedParts = [Data]()
        var offset: UInt64 = 0
        func append(_ bytes: Data) throws {
            for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: 65536) {
                try Task.checkCancellation()
                let slice = bytes[start..<min(start + 65536, bytes.endIndex)]
                if cloned {
                    let previous = try file.read(upToCount: slice.count)
                    if previous == slice { offset += UInt64(slice.count); continue }
                    try file.seek(toOffset: offset)
                }
                try file.write(contentsOf: slice)
                offset += UInt64(slice.count)
            }
        }
        do {
            let prefix = Data(("\"" + marker).utf8)
            var cursor = json.startIndex
            var used = Set<Int>()
            while let range = json.range(of: prefix, in: cursor..<json.endIndex) {
                guard let end = json[range.upperBound...].firstIndex(of: 34),
                      let index = Int(String(decoding: json[range.upperBound..<end], as: UTF8.self)),
                      parts.indices.contains(index), used.insert(index).inserted else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try append(json[cursor...range.lowerBound])
                let bytes = parts[index]
                let startOffset = Int(offset)
                let chunk = 768 * 1024
                for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: chunk) {
                    try Task.checkCancellation()
                    let stop = min(start + chunk, bytes.endIndex)
                    try autoreleasepool { try append(bytes[start..<stop].base64EncodedData()) }
                }
                if Int(offset)-startOffset >= 4096 {
                    offsets.append(startOffset..<Int(offset))
                    indexedParts.append(bytes)
                }
                cursor = end
            }
            guard used.count == parts.count else { throw CocoaError(.fileWriteUnknown) }
            try append(json[cursor...])
            if cloned { try file.truncate(atOffset: offset) }
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
        try Task.checkCancellation()
        let prepared = NativeOpenCache.Identity(temporary)
        var directory: ObjCBool = false
        if fm.fileExists(atPath: destination.path, isDirectory: &directory) {
            guard !directory.boolValue, let initial, initial == NativeDocumentStamp(at: destination) else {
                throw CocoaError(.fileWriteFileExists)
            }
            _ = try fm.replaceItemAt(destination, withItemAt: temporary)
        } else {
            guard initial == nil else { throw CocoaError(.fileWriteUnknown) }
            try fm.moveItem(at: temporary, to: destination)
        }
        if parts.isEmpty { NativeReader.rememberTextPages(json,at:destination) }
        if !offsets.isEmpty,let prepared,let live = NativeOpenCache.Identity(destination),
           live.inode == prepared.inode,live.device == prepared.device,live.size == prepared.size,
           live.time == prepared.time,live.nanos == prepared.nanos {
            let entry = NativeOpenCache.Index(source:live,spans:offsets,pages:[])
            NativeOpenCache.save(entry,at:destination)
            NativeOpenCache.warm(entry,items:indexedParts,url:destination)
        }
    }
}
