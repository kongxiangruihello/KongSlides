import Foundation
import Darwin

struct NativeReadStats:Sendable {
    var indexing = 0.0
    var media = 0.0
    var pages = 0.0
    var count = 0
    var batches = 0
}

// The on-disk format stays identical. Index quoted spans without materializing
// base64 as Strings. Only a Data decode may consume a temporary reference.
enum NativeReader {
    private enum Retry:Error { case standard }
    private struct Plan {
        var compact = Data()
        var spans = [Range<Int>]()
        let marker = "@media-\(UUID().uuidString):"
        var pages = [Range<Int>]()
    }

    static func read(_ url:URL) throws -> (deck:Deck,stats:NativeReadStats?) {
        try Task.checkCancellation()
        let start = OpenTiming.now
        let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        if bytes.count >= 192*1024 {
            do {
                let plan = try index(bytes)
                let indexed = OpenTiming.now
                let items = try parallel(plan.spans.count) { i -> Data in
                    let range = plan.spans[i]
                    // A Data slice shares the mapping and does not retain a copied String.
                    let slice = bytes[range]
                    if let value = Data(base64Encoded:slice) { return value }
                    // Older JSONEncoder versions escape forward slashes.
                    guard slice.contains(92) else { throw Retry.standard }
                    return try JSONDecoder().decode(Data.self,from:bytes[(range.lowerBound-1)...range.upperBound])
                }
                let decoded = OpenTiming.now
                let result = try assemble(plan,items)
                try Task.checkCancellation()
                let deck = try result.validated()
                let stats = NativeReadStats(indexing:indexed-start,media:decoded-indexed,pages:OpenTiming.now-decoded,
                                             count:items.count,batches:max(1,plan.pages.count))
                return (deck,stats)
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        return (try JSONDecoder().decode(Deck.self,from:bytes).validated(),nil)
    }

    private static func index(_ bytes:Data) throws -> Plan {
        var plan = Plan()
        try bytes.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress,raw[0] == 123 else { throw Retry.standard }
            let end = raw.count
            var pos = 0,copyStart = 0
            func quote(_ offset:Int) throws -> Int {
                guard offset < end,let p = memchr(base.advanced(by:offset),34,end-offset) else { throw Retry.standard }
                return base.distance(to:UnsafeRawPointer(p))
            }
            var lastCheck = 0
            while pos < end {
                if pos-lastCheck >= 1024*1024 { try Task.checkCancellation(); lastCheck = pos }
                guard let p = memchr(base.advanced(by:pos),34,end-pos) else { break }
                let first = base.distance(to:UnsafeRawPointer(p))+1
                var last = try quote(first)
                while last > first && raw[last-1] == 92 {
                    var j = last
                    while j > first && raw[j-1] == 92 { j -= 1 }
                    if (last-j)%2 == 0 { break }
                    last = try quote(last+1)
                }
                pos = last+1
                guard last-first >= 4096 else { continue }
                // NativeWriter emits dictionary entries as "uuid","base64".
                // Match only those and known embedded Data fields, so long notes
                // or pasted text never force a second decode of the whole file.
                let prefix = UnsafeRawBufferPointer(rebasing:raw[max(0,first-40)..<first])
                let imageEntry = prefix.count == 40 && prefix[0] == 34 && prefix[37] == 34 &&
                    prefix[38] == 44 && prefix[9] == 45 && prefix[14] == 45 && prefix[19] == 45 && prefix[24] == 45
                guard imageEntry || ["\"bytes\":\"","\"vectorPDF\":\"","\"picture\":\""].contains(where:{
                    prefix.suffix($0.utf8.count).elementsEqual($0.utf8)
                }) else { continue }
                let c = raw[first]
                guard (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) ||
                        c == 43 || c == 47 || c == 92 else { continue }
                plan.compact.append(bytes[copyStart..<first])
                plan.compact.append(contentsOf:(plan.marker+String(plan.spans.count)).utf8)
                plan.spans.append(first..<last)
                copyStart = last
            }
            if copyStart == 0 { plan.compact = bytes }
            else { plan.compact.append(bytes[copyStart...]) }
        }
        plan.pages = try pageRanges(plan.compact)
        guard !plan.spans.isEmpty || !plan.pages.isEmpty else { throw Retry.standard }
        return plan
    }

    // Only split the top-level slides array, and only at object boundaries.
    // Each batch is decoded as a complete array. The remaining header also
    // goes through Codable, preserving required fields and unknown keys.
    private static func pageRanges(_ bytes:Data) throws -> [Range<Int>] {
        guard bytes.count > 128*1024 else { return [] }
        return try bytes.withUnsafeBytes { (b:UnsafeRawBufferPointer) -> [Range<Int>] in
            guard let base = b.baseAddress else { return [] }
            var i = 0,level = 0,begin = -1,n = 0
            var ranges = [Range<Int>]()
            let key = Array("\"slides\":[".utf8)
            while i < b.count {
                switch b[i] {
                case 34:
                    if level == 1 && i+key.count < b.count && b[i..<(i+key.count)].elementsEqual(key) {
                        if begin >= 0 || !ranges.isEmpty { throw Retry.standard }
                        i += key.count; level += 1; begin = i; continue
                    }
                    repeat {
                        i += 1
                        guard i < b.count,let ptr = memchr(base.advanced(by:i),34,b.count-i) else { throw Retry.standard }
                        i = base.distance(to:UnsafeRawPointer(ptr))
                        var j = i
                        while j > 0 && b[j-1] == 92 { j -= 1 }
                        if (i-j)%2 == 0 { break }
                    } while true
                case 123,91: level += 1
                case 125,93:
                    if begin >= 0 && level == 2 && b[i] == 93 {
                        guard !ranges.isEmpty else { return [] }
                        guard i > begin && b[begin] == 123 && b[i-1] == 125 else { throw Retry.standard }
                        ranges.append(begin..<i)
                        begin = -1
                    }
                    level -= 1
                case 44 where begin >= 0 && level == 2:
                    n += 1
                    if n%96 == 0 {
                        try Task.checkCancellation()
                        guard i > begin && b[begin] == 123 && b[i-1] == 125 else { throw Retry.standard }
                        ranges.append(begin..<i); begin = i+1
                    }
                default:break
                }
                i += 1
            }
            guard level == 0 && begin == -1 else { throw Retry.standard }
            return ranges
        }
    }

    private final class Usage:@unchecked Sendable {
        let lock = NSLock()
        var seen = Set<Int>()
        func record(_ i:Int) throws {
            lock.lock(); defer { lock.unlock() }
            guard seen.insert(i).inserted else { throw Retry.standard }
        }
    }
    private static func assemble(_ plan:Plan,_ items:[Data]) throws -> Deck {
        let usage = Usage()
        func decoder() -> JSONDecoder {
            let d = JSONDecoder()
            if !items.isEmpty {
                d.dataDecodingStrategy = .custom { source in
                    let value = try source.singleValueContainer().decode(String.self)
                    if value.hasPrefix(plan.marker),let i = Int(value.dropFirst(plan.marker.count)),items.indices.contains(i) {
                        try usage.record(i)
                        return items[i]
                    }
                    guard let data = Data(base64Encoded:value) else { throw Retry.standard }
                    return data
                }
            }
            return d
        }
        var deck:Deck
        if let first = plan.pages.first,let last = plan.pages.last {
            var header = Data(plan.compact[..<first.lowerBound])
            header.append(plan.compact[last.upperBound...])
            deck = try decoder().decode(Deck.self,from:header)
            guard deck.slides.isEmpty else { throw Retry.standard }
            let batches = try parallel(plan.pages.count) { i -> [Slide] in
                var chunk = Data([91])
                chunk.append(plan.compact[plan.pages[i]])
                chunk.append(93)
                return try decoder().decode([Slide].self,from:chunk)
            }
            deck.slides = batches.flatMap { $0 }
        } else { deck = try decoder().decode(Deck.self,from:plan.compact) }
        guard usage.seen.count == items.count else { throw Retry.standard }
        return deck
    }

    private final class Queue<T>:@unchecked Sendable {
        let lock = NSLock()
        var next = 0
        var result:[T?]
        var error:Error?
        init(_ n:Int) { result = Array(repeating:nil,count:n) }
        func claim() -> Int? {
            lock.lock(); defer { lock.unlock() }
            guard error == nil,next < result.count else { return nil }
            defer { next += 1 }; return next
        }
        func put(_ item:T,_ i:Int) { lock.lock(); result[i] = item; lock.unlock() }
        func fail(_ e:Error) { lock.lock(); error = e; lock.unlock() }
    }
    private static func parallel<T>(_ n:Int,_ work:(Int)throws->T) throws -> [T] {
        guard n > 0 else { return [] }
        let queue = Queue<T>(n)
        let limit = min(n,6,max(1,ProcessInfo.processInfo.activeProcessorCount-1))
        try Task.checkCancellation()
        return try withExtendedLifetime(queue) {
            DispatchQueue.concurrentPerform(iterations:limit) { _ in
                while let i = queue.claim() {
                    do { try autoreleasepool { queue.put(try work(i),i) } }
                    catch { queue.fail(error); return }
                }
            }
            try Task.checkCancellation()
            if let error = queue.error { throw error }
            return try queue.result.map { guard let value = $0 else { throw Retry.standard };return value }
        }
    }
}
