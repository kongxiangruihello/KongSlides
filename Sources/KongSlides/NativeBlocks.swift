import Foundation
import Darwin
import CryptoKit

// Read big base64 values through bounded windows. Avoid faulting every page of
// the document mapping while the decoded assets are also live.
final class NativeBlockInput:@unchecked Sendable {
    static let threshold = 192*1024*1024
    let handle:FileHandle
    let count:Int
    init?(_ url:URL,_ stamp:NativeOpenCache.Identity?,size:Int) {
        guard size >= Self.threshold,let stamp,stamp.size == size,
              let h = try? FileHandle(forReadingFrom:url),NativeOpenCache.Identity(url) == stamp else { return nil }
        handle = h; count = size
    }
    static func window(_ fd:Int32,_ range:Range<Int>) throws -> Data {
        if range.isEmpty { return Data() }
        let page = Int(getpagesize())
        let delta = range.lowerBound % page
        let length = range.count+delta
        guard let ptr = mmap(nil,length,PROT_READ | PROT_WRITE,MAP_PRIVATE,fd,off_t(range.lowerBound-delta)),ptr != MAP_FAILED else {
            throw CocoaError(.fileReadUnknown)
        }
        return Data(bytesNoCopy:ptr.advanced(by:delta),count:range.count,deallocator:.custom { start,n in
            munmap(start.advanced(by:-delta),n+delta)
        })
    }
    func read(_ range:Range<Int>) throws -> Data {
        guard range.lowerBound >= 0,range.upperBound <= count else { throw CocoaError(.fileReadCorruptFile) }
        return try Self.window(handle.fileDescriptor,range)
    }
    // Only the serial index pass uses this sliding read-ahead window.
    private var window = Data()
    private var startOfWindow = 0
    func finishScan() { window = Data() }
    func quote(from start:Int) throws -> Int {
        var p = start
        while p < count {
            try Task.checkCancellation()
            if p < startOfWindow || p >= startOfWindow+window.count {
                startOfWindow = p
                window = try read(p..<min(count,p+4*1024*1024))
            }
            let end = startOfWindow+window.count
            if let index = window[(p-startOfWindow)...].withUnsafeBytes({ (b:UnsafeRawBufferPointer) -> Int? in
                guard let ptr = memchr(b.baseAddress!,34,b.count) else { return nil }
                return b.baseAddress!.distance(to:UnsafeRawPointer(ptr))
            }) { return p+index }
            p = end
        }
        throw CocoaError(.fileReadCorruptFile)
    }
}

enum NativeBlocks {
    static let mb = 1024*1024
    static let capacity = 4*1024*mb
    static let chunk = 4*mb
    struct Block:Codable {
        let first:Int
        let sizes:[Int]
        let file:NativeOpenCache.Identity
        let digest:String
    }
    struct Loaded {
        var items:[Data]
        var block:Block?
        var hit:Bool
    }
    static func budget(available:Int) -> Int {
        min(capacity,max(0,available-1024*mb)/3)
    }
    static func groups(_ spans:[Range<Int>]) -> [Range<Int>] {
        var result = [Range<Int>]()
        var first = 0,total = 0
        for i in spans.indices {
            if total > 0 && total+spans[i].count > 128*mb {
                result.append(first..<i); first = i; total = 0
            }
            total += spans[i].count
        }
        if first < spans.count { result.append(first..<spans.count) }
        return result
    }
    static func verify(_ file:URL,_ block:Block) throws -> Bool {
        let h = try FileHandle(forReadingFrom:file)
        defer { try? h.close() }
        var hash = SHA256()
        for start in stride(from:0,to:Int(block.file.size),by:chunk) {
            try Task.checkCancellation()
            let end = min(Int(block.file.size),start+chunk)
            let data = try NativeBlockInput.window(h.fileDescriptor,start..<end)
            hash.update(data:data)
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined() == block.digest
    }
    static func load(_ range:Range<Int>,prior:Block?,source:NativeBlockInput,
                     spans:[Range<Int>],url:URL,keep:Bool) throws -> Loaded {
        let target = NativeOpenCache.path(url,"block\(range.lowerBound)")
        if let prior,prior.first == range.lowerBound,prior.sizes.count == range.count,
           NativeOpenCache.Identity(target) == prior.file,
           (try? verify(target,prior)) == true,
           let data = try? Data(contentsOf:target,options:.alwaysMapped),
           NativeOpenCache.Identity(target) == prior.file,
           let items = NativeOpenCache.slices(data,prior.sizes) {
            return Loaded(items:items,block:prior,hit:true)
        }
        try Task.checkCancellation()
        let estimate = range.reduce(0) { $0 + spans[$1].count/4*3 }
        if let free = try? NativeOpenCache.folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           free < 512*mb + estimate { throw CocoaError(.fileWriteOutOfSpace) }
        let temp = NativeOpenCache.folder.appendingPathComponent(UUID().uuidString+".part")
        let fm = FileManager.default
        guard fm.createFile(atPath:temp.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? fm.removeItem(at:temp) }
        let writer = try FileHandle(forWritingTo:temp)
        defer { try? writer.close() }
        var sizes = [Int](),hash = SHA256()
        for i in range {
            let span = spans[i]
            var size = 0
            for pos in stride(from:span.lowerBound,to:span.upperBound,by:chunk) {
                try Task.checkCancellation()
                let end = min(span.upperBound,pos+chunk)
                try autoreleasepool {
                    let encoded = try source.read(pos..<end)
                    guard (end == span.upperBound || encoded.last != 61),
                          let data = Data(base64Encoded:encoded),!data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                    if keep { hash.update(data:data) }
                    try writer.write(contentsOf:data)
                    size += data.count
                }
            }
            sizes.append(size)
        }
        try writer.close()
        let mapped = try Data(contentsOf:temp,options:.alwaysMapped)
        guard let items = NativeOpenCache.slices(mapped,sizes) else { throw CocoaError(.fileReadCorruptFile) }
        var block:Block?
        if keep,rename(temp.path,target.path) == 0,let identity = NativeOpenCache.Identity(target) {
            block = Block(first:range.lowerBound,sizes:sizes,file:identity,
                          digest:hash.finalize().map { String(format:"%02x",$0) }.joined())
        }
        return Loaded(items:items,block:block,hit:false)
    }
}
