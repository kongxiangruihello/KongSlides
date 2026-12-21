import Foundation
import Darwin

struct NativeReadStats:Sendable {
    var fileBytes = 0,mediaBytes = 0
    var blockCount = 0,blockHits = 0,retainedBlocks = 0
    var mapping = 0.0
    var indexHit = false,mediaHit = false
    var previewTime = 0.0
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
    private struct SourceChanged:LocalizedError { var errorDescription:String? { "读取期间课件已变更，请重新打开。" } }
    private struct Plan {
        var compact = Data()
        var spans = [Range<Int>]()
        let marker = "@media-\(UUID().uuidString):"
        var pages = [Range<Int>]()
    }

    static func read(_ url:URL,preferred:UUID? = nil,useBlocks:Bool = true,
                     preview:((Slide,[UUID:Data],SlideCanvas,Int,Int)->Void)? = nil) throws -> (deck:Deck,stats:NativeReadStats?) {
        try Task.checkCancellation()
        let start = OpenTiming.now
        let stamp = NativeOpenCache.Identity(url)
        let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        let input = useBlocks ? NativeBlockInput(url,stamp,size:bytes.count) : nil
        let mappedAt = OpenTiming.now
        if bytes.count >= 192*1024 {
            let cached = NativeOpenCache.lookup(url,stamp)
            for attempt in (cached == nil ? 1 : 0)...1 {
                do {
                    let prior = attempt == 0 ? cached : nil
                    let plan = try prior.map { try restore($0,bytes) } ?? index(bytes,input)
                    input?.finishScan()
                    let indexed = OpenTiming.now
                    let mapped = prior.flatMap { NativeOpenCache.mapped($0,url:url) }
                    let mediaChecked = OpenTiming.now
                    if let preview,mapped == nil,prior?.blocks == nil,!plan.pages.isEmpty && bytes.count >= 8*1024*1024 {
                        try? firstView(plan,bytes,preferred,preview)
                    }
                    try Task.checkCancellation()
                    let mediaStart = OpenTiming.now
                    var blocks = [NativeBlocks.Block]()
                    var hits = 0,groupCount = 0
                    let items:[Data]
                    if let mapped { items = mapped }
                    else if let input,!plan.spans.isEmpty {
                        let dir = NativeOpenCache.folder
                        try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                        let available = (try? dir.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0
                        let groups = NativeBlocks.groups(plan.spans)
                        groupCount = groups.count
                        var remaining = NativeBlocks.budget(available:available)
                        var keep = Set<Int>()
                        for group in groups.sorted(by:{ $0.count > $1.count }) {
                            let estimated = group.reduce(0) { $0+plan.spans[$1].count/4*3 }
                            if remaining >= estimated { remaining -= estimated; keep.insert(group.lowerBound) }
                        }
                        let retained = keep
                        let loaded = try parallel(groups.count,maxWorkers:4) { j -> NativeBlocks.Loaded in
                            let group = groups[j]
                            let old = prior?.blocks?.first(where:{ $0.first == group.lowerBound })
                            do {
                                return try NativeBlocks.load(group,prior:old,source:input,spans:plan.spans,url:url,keep:retained.contains(group.lowerBound))
                            } catch is CancellationError { throw CancellationError() }
                            catch {
                                // Low disk space or legacy JSON escaping: fall back only for this block.
                                let values = try group.map { try decode(bytes,plan.spans[$0]) }
                                return NativeBlocks.Loaded(items:values,block:nil,hit:false)
                            }
                        }
                        items = loaded.flatMap { $0.items }
                        blocks = loaded.compactMap { $0.block }
                        hits = loaded.filter { $0.hit }.count
                    } else {
                        items = try parallel(plan.spans.count) { i in try decode(bytes,plan.spans[i]) }
                    }
                    let decoded = OpenTiming.now
                    let result = try assemble(plan,items)
                    try Task.checkCancellation()
                    let deck = try result.validated()
                    let checked = OpenTiming.now
                    if input != nil && stamp != NativeOpenCache.Identity(url) { throw SourceChanged() }
                    if let stamp,stamp == NativeOpenCache.Identity(url) {
                        var entry = prior ?? NativeOpenCache.Index(source:stamp,spans:plan.spans,pages:plan.pages)
                        if prior == nil || entry.pages != plan.pages || (mapped == nil && prior?.storage != nil) || hits < groupCount {
                            entry = NativeOpenCache.Index(source:stamp,spans:plan.spans,pages:plan.pages,
                                storage:mapped == nil ? nil : prior?.storage,lengths:mapped == nil ? nil : prior?.lengths,
                                checksum:mapped == nil ? nil : prior?.checksum,blocks:blocks.isEmpty ? nil : blocks)
                            NativeOpenCache.save(entry,at:url)
                            NativeOpenCache.queue.async { NativeOpenCache.prune() }
                        }
                        if mapped == nil && input == nil { NativeOpenCache.warm(entry,items:items,url:url) }
                    }
                    var stats = NativeReadStats()
                    stats.blockCount = groupCount; stats.blockHits = hits; stats.retainedBlocks = blocks.count
                    stats.fileBytes = bytes.count; stats.mediaBytes = items.reduce(0) { $0+$1.count }
                    stats.mapping = mappedAt-start; stats.indexing = indexed-mappedAt
                    stats.media = (decoded-mediaStart) + (mediaChecked-indexed)
                    stats.previewTime = mediaStart-mediaChecked
                    stats.pages = checked-decoded; stats.indexHit = prior != nil; stats.mediaHit = mapped != nil || (hits > 0 && hits == groupCount)
                    stats.count = items.count; stats.batches = max(1,plan.pages.count)
                    return (deck,stats)
                } catch is CancellationError { throw CancellationError() }
                catch let changed as SourceChanged { throw changed }
                catch { try Task.checkCancellation() }
            }
        }
        return (try JSONDecoder().decode(Deck.self,from:bytes).validated(),nil)
    }

    private static func decode(_ bytes:Data,_ range:Range<Int>) throws -> Data {
        let slice = bytes[range]
        if let value = Data(base64Encoded:slice) { return value }
        guard slice.contains(92) else { throw Retry.standard }
        return try JSONDecoder().decode(Data.self,from:bytes[(range.lowerBound-1)...range.upperBound])
    }

    private static func restore(_ entry:NativeOpenCache.Index,_ bytes:Data) throws -> Plan {
        var plan = Plan()
        var offset = 0
        for (i,r) in entry.spans.enumerated() {
            guard r.lowerBound > offset,r.upperBound < bytes.count,r.count >= 4096,
                  bytes[r.lowerBound-1] == 34,bytes[r.upperBound] == 34 else { throw Retry.standard }
            plan.compact.append(bytes[offset..<r.lowerBound])
            plan.compact.append(contentsOf:(plan.marker+String(i)).utf8)
            offset = r.upperBound
        }
        if offset == 0 { plan.compact = bytes } else { plan.compact.append(bytes[offset...]) }
        plan.spans = entry.spans
        for r in entry.pages {
            guard r.lowerBound > 0,r.upperBound < plan.compact.count,r.lowerBound < r.upperBound,
                  plan.compact[r.lowerBound] == 123,plan.compact[r.upperBound-1] == 125 else { throw Retry.standard }
        }
        plan.pages = entry.pages.isEmpty ? try pageRanges(plan.compact) : entry.pages
        return plan
    }

    // Resolve by stable slide UUID. Only hydrate the chosen slide's image blobs
    // for its preview. The editor still receives a complete, validated document.
    private static func firstView(_ plan:Plan,_ bytes:Data,_ preferred:UUID?,
                                  _ show:(Slide,[UUID:Data],SlideCanvas,Int,Int)->Void) throws {
        guard let first = plan.pages.first,let last = plan.pages.last else { return }
        struct Header:Decodable { var images:[UUID:String];var canvas:SlideCanvas? }
        struct PageID:Decodable { var id:UUID }
        var header = Data(plan.compact[..<first.lowerBound]);header.append(plan.compact[last.upperBound...])
        let decoder = JSONDecoder()
        let meta = try decoder.decode(Header.self,from:header)
        let canvas = meta.canvas ?? .widescreen
        guard canvas.isValid else { return }
        func batch(_ i:Int) -> Data {
            var d = Data([91]); d.append(plan.compact[plan.pages[i]]); d.append(93); return d
        }
        var group = 0
        if let preferred {
            let key = Data(preferred.uuidString.utf8)
            for (i,r) in plan.pages.enumerated() where plan.compact.range(of:key,in:r) != nil {
                if try decoder.decode([PageID].self,from:batch(i)).contains(where:{$0.id == preferred}) { group = i;break }
            }
        }
        let tail = try decoder.decode([PageID].self,from:batch(plan.pages.count-1))
        func unpack(_ key:String) throws -> Data {
            if key.hasPrefix(plan.marker),let i = Int(key.dropFirst(plan.marker.count)),plan.spans.indices.contains(i) {
                return try decode(bytes,plan.spans[i])
            }
            guard let data = Data(base64Encoded:key) else { throw Retry.standard }
            return data
        }
        // Never decode movies or unrelated embedded assets just for a preview.
        decoder.dataDecodingStrategy = .custom { _ in Data() }
        let pages = try decoder.decode([Slide].self,from:batch(group))
        let local = pages.firstIndex(where:{$0.id == preferred}) ?? 0
        guard pages.indices.contains(local) else { return }
        let page = pages[local]
        guard page.objects.allSatisfy({ $0.movie == nil && $0.vectorPDF == nil }) else { return }
        var images = [UUID:Data]()
        for id in Set(page.objects.compactMap(\.imageID)) {
            if let key = meta.images[id] { images[id] = try unpack(key) }
        }
        _ = try Deck(slides:[page],images:images,canvas:canvas).validated()
        show(page,images,canvas,group*96+local+1,(plan.pages.count-1)*96+tail.count)
    }

    private static func index(_ bytes:Data,_ input:NativeBlockInput?) throws -> Plan {
        var plan = Plan()
        try bytes.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress,raw[0] == 123 else { throw Retry.standard }
            let end = raw.count
            if end >= 64*1024*1024 && input == nil {
                // Large first opens traverse the mapping from beginning to end.
                _ = madvise(UnsafeMutableRawPointer(mutating:base),end,MADV_SEQUENTIAL)
            }
            var pos = 0,copyStart = 0
            func quote(_ offset:Int) throws -> Int {
                guard offset < end else { throw Retry.standard }
                let window = input == nil ? end-offset : min(16384,end-offset)
                if let p = memchr(base.advanced(by:offset),34,window) { return base.distance(to:UnsafeRawPointer(p)) }
                guard let input else { throw Retry.standard }
                return try input.quote(from:offset+window)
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
    static func rememberTextPages(_ bytes:Data,at url:URL) {
        guard bytes.count >= 192*1024,let stamp = NativeOpenCache.Identity(url),
              let pages = try? pageRanges(bytes),!pages.isEmpty,stamp.size == bytes.count,
              let original = try? Data(contentsOf:url,options:.mappedIfSafe),original == bytes else { return }
        NativeOpenCache.save(.init(source:stamp,spans:[],pages:pages),at:url)
        NativeOpenCache.queue.async { NativeOpenCache.prune() }
    }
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
    private static func parallel<T>(_ n:Int,maxWorkers:Int = 6,_ work:(Int)throws->T) throws -> [T] {
        guard n > 0 else { return [] }
        let queue = Queue<T>(n)
        let limit = min(n,maxWorkers,max(1,ProcessInfo.processInfo.activeProcessorCount-1))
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
