import Foundation
import Darwin

struct OpenTiming {
    let fileName: String
    let pageCount: Int
    let requestedAt: Double
    let readAndConvert: Double
    let imagePreparation: Double
    let uiInstalledAt: Double
    var cacheHit = false
    var nativeStats:NativeReadStats? = nil
    var previewReady: Double?
    var previewShown:Double?
    var firstDraw: Double?
    var displayImagePreparation: Double?
    var readyAfterDraw: Double?

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    static var footprint:Int? {
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to:&vm) { ptr in
            ptr.withMemoryRebound(to:integer_t.self,capacity:Int(count)) { words in
                task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),words,&count)
            }
        }
        return result == KERN_SUCCESS ? Int(vm.phys_footprint) : nil
    }

    var report: String {
        func ms(_ seconds: Double?) -> String {
            seconds.map { "\(Int(($0 * 1000).rounded())) 毫秒" } ?? "等待记录"
        }
        let detail = nativeStats.map { s in
            var usage = rusage()
            let peak = getrusage(RUSAGE_SELF,&usage) == 0 ? "\(usage.ru_maxrss/1048576) MiB" : "未记录"
            let blocks = s.blockCount > 0 ? "\n媒体分块　命中 \(s.blockHits) / \(s.blockCount)，保留 \(s.retainedBlocks) 块" : ""
            return "\n课件大小　\(s.fileBytes/1048576) MiB\n文件映射准备　\(ms(s.mapping))\n文件索引（\(s.indexHit ? "复用" : "新建")）　\(ms(s.indexing))\n索引媒体　\(s.count) 项，\(s.mediaBytes/1048576) MiB\(blocks)\n媒体\(s.blockCount > 0 ? "分块读取" : (s.mediaHit ? "缓存校验与映射" : "解码"))　\(ms(s.media))\n当前页预览准备　\(ms(s.previewTime))\n页面解析与校验（\(s.batches) 批）　\(ms(s.pages))\n应用进程峰值内存　\(peak)"
        } ?? ""
        return """
        \(fileName) · \(pageCount) 页
        读取方式　\(cacheHit ? "使用上次导入缓存" : (nativeStats?.indexHit == true ? "原文件与本机索引" : "读取原文件"))\(detail)
        预览数据就绪　\(previewReady == nil ? "未使用" : ms(previewReady))\(previewShown.map { "\n预览界面显示　"+ms($0) } ?? "")
        文件读取与结构转换（含图片）　\(ms(readAndConvert + imagePreparation))
        \(nativeStats == nil ? "图片处理累计（与转换重叠）　"+ms(imagePreparation) : "读取模式　原生分批读取")
        安装文稿与恢复页码　\(ms(max(0, uiInstalledAt - requestedAt - readAndConvert - imagePreparation)))
        首屏图片解码与缓存读取　\(ms(displayImagePreparation))
        首屏绘制提交　\(ms(firstDraw))
        打开至全文可编辑　\(ms(readyAfterDraw))
        """
    }
}
