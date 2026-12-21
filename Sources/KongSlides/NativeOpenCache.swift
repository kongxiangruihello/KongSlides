import Foundation
import Darwin
import CryptoKit

// Disposable local accelerators. No change to the portable native document.
// Keep only byte ranges in the index; always read text and page IDs from source.
enum NativeOpenCache {
    static let folder = URL.cachesDirectory.appendingPathComponent("KongSlides/NativeOpen-v1")
    static let queue = DispatchQueue(label:"KongSlides.NativeOpenCache",qos:.utility)
    static let limit = 1536*1024*1024
    struct Identity:Codable,Equatable {
        let device:Int32, inode:UInt64, size:Int64
        let time:Int, nanos:Int, change:Int, changeNanos:Int
        init?(_ url:URL) {
            var info = stat()
            guard lstat(url.path,&info) == 0,(info.st_mode & S_IFMT) == S_IFREG else { return nil }
            device = info.st_dev; inode = info.st_ino; size = info.st_size
            time = info.st_mtimespec.tv_sec; nanos = info.st_mtimespec.tv_nsec
            change = info.st_ctimespec.tv_sec; changeNanos = info.st_ctimespec.tv_nsec
        }
    }
    struct Index:Codable {
        let source:Identity
        let spans:[Range<Int>]
        let pages:[Range<Int>]
        var storage:Identity?
        var lengths:[Int]?
        var checksum:String?
        var blocks:[NativeBlocks.Block]?
    }
    static func path(_ url:URL,_ suffix:String) -> URL {
        folder.appendingPathComponent(LargeMedia.digest(Data(url.standardizedFileURL.path.utf8))).appendingPathExtension(suffix)
    }
    static func lookup(_ url:URL,_ stamp:Identity?) -> Index? {
        let file = path(url,"idx")
        guard let stamp,let info = Identity(file),info.size > 64,info.size <= 16*1024*1024,
              let data = try? Data(contentsOf:file),data.count > 64 else { return nil }
        let body = Data(data.dropFirst(64))
        guard data.prefix(64).elementsEqual(LargeMedia.digest(body).utf8),
              let entry = try? PropertyListDecoder().decode(Index.self,from:body),
              entry.source == stamp else { return nil }
        return entry
    }
    static func save(_ entry:Index,at url:URL) {
        guard Identity(url) == entry.source else { return }
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let body = try PropertyListEncoder().encode(entry)
            guard body.count < 16*1024*1024 else { return }
            var data = Data(LargeMedia.digest(body).utf8)
            data.append(body)
            try data.write(to:path(url,"idx"),options:.atomic)
        } catch { /* Cache availability must never affect a document save. */ }
    }
    static func mapped(_ entry:Index,url:URL) -> [Data]? {
        let file = path(url,"media")
        guard let stamp = entry.storage,stamp.size > 0,stamp.size <= Int64(limit),
              let sizes = entry.lengths,sizes.count == entry.spans.count,Identity(file) == stamp,
              let bytes = try? Data(contentsOf:file,options:.alwaysMapped),
              bytes.count == stamp.size,Identity(file) == stamp,
              LargeMedia.digest(bytes) == entry.checksum else { return nil }
        return slices(bytes,sizes)
    }
    static func slices(_ bytes:Data,_ sizes:[Int]) -> [Data]? {
        // Rebase each immutable slice to zero for consumers that subscript by offset.
        return bytes.withUnsafeBytes { (raw:UnsafeRawBufferPointer) -> [Data]? in
            guard let base = raw.baseAddress else { return nil }
            var out = [Data](),offset = 0
            for size in sizes {
                guard size > 0,size <= bytes.count-offset else { return nil }
                let ptr = UnsafeMutableRawPointer(mutating:base.advanced(by:offset))
                let slice = NSData(bytesNoCopy:ptr,length:size,deallocator:{ [bytes] _,_ in withExtendedLifetime(bytes) {} })
                out.append(Data(referencing:slice))
                offset += size
            }
            return offset == bytes.count ? out : nil
        }
    }
    static func warm(_ entry:Index,items:[Data],url:URL) {
        let total = items.reduce(0) { $0+$1.count }
        guard entry.source.size < Int64(NativeBlockInput.threshold),total >= 4*1024*1024,total <= limit,items.count == entry.spans.count else { return }
        queue.async {
            guard Identity(url) == entry.source,
                  let free = try? folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,
                  free > total+512*1024*1024 else { return }
            let temporary = folder.appendingPathComponent(UUID().uuidString+".tmp")
            let fm = FileManager.default
            defer { try? fm.removeItem(at:temporary) }
            do {
                guard fm.createFile(atPath:temporary.path,contents:nil,attributes:[.posixPermissions:0o600]) else { return }
                let file = try FileHandle(forWritingTo:temporary)
                defer { try? file.close() }
                var hash = SHA256()
                for part in items {
                    hash.update(data:part)
                    try file.write(contentsOf:part)
                }
                try file.close()
                guard Identity(url) == entry.source else { return }
                let target = path(url,"media")
                guard rename(temporary.path,target.path) == 0,let stored = Identity(target) else { return }
                var indexed = entry
                indexed.lengths = items.map(\.count)
                indexed.storage = stored
                indexed.checksum = hash.finalize().map { String(format:"%02x",$0) }.joined()
                save(indexed,at:url)
            } catch { return }
            prune()
        }
    }
    static func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) else { return }
        let entries = files.compactMap { url -> (URL,Identity)? in
            guard let stamp = Identity(url) else { return nil }
            if url.pathExtension == "part" {
                if stamp.time < Int(Date().timeIntervalSince1970)-86400,Identity(url) == stamp {
                    try? fm.removeItem(at:url)
                }
                return nil
            }
            return (url,stamp)
        }.sorted { $0.1.time > $1.1.time }
        var used:Int64 = 0
        for (i,item) in entries.enumerated() {
            used += item.1.size
            if i >= 128 || used > Int64(NativeBlocks.capacity) || item.1.time < Int(Date().timeIntervalSince1970)-7*86400 {
                if Identity(item.0) == item.1 { try? fm.removeItem(at:item.0) }
            }
        }
    }
}
