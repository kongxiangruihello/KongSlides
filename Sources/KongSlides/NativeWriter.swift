import Foundation

// Keep the existing Codable representation. Large media are encoded in
// multiples of three bytes, so padding occurs only at the end of each value.
enum NativeWriter {
    static func write(_ deck: Deck, to destination: URL) throws {
        let initial = NativeDocumentStamp(at: destination)
        let encoder = JSONEncoder()
        var parts = [Data]()
        let marker = "KongSlides-\(UUID().uuidString)-"
        encoder.dataEncodingStrategy = .custom { data, target in
            var value = target.singleValueContainer()
            try value.encode(marker + String(parts.count))
            parts.append(data)
        }
        let json = try encoder.encode(deck)
        guard !parts.isEmpty else {
            try json.write(to: destination, options: .atomic)
            return
        }
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent("document")
        try Data().write(to: temporary, options: .withoutOverwriting)
        let file = try FileHandle(forWritingTo: temporary)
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
                try file.write(contentsOf: json[cursor...range.lowerBound])
                let bytes = parts[index]
                let chunk = 768 * 1024
                for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: chunk) {
                    try Task.checkCancellation()
                    let stop = min(start + chunk, bytes.endIndex)
                    try file.write(contentsOf: bytes[start..<stop].base64EncodedData())
                }
                cursor = end
            }
            guard used.count == parts.count else { throw CocoaError(.fileWriteUnknown) }
            try file.write(contentsOf: json[cursor...])
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
        try Task.checkCancellation()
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
    }
}
