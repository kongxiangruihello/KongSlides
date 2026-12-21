import Foundation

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
    var firstDraw: Double?
    var displayImagePreparation: Double?
    var readyAfterDraw: Double?

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    var report: String {
        func ms(_ seconds: Double?) -> String {
            seconds.map { "\(Int(($0 * 1000).rounded())) 毫秒" } ?? "等待记录"
        }
        let detail = nativeStats.map { s in
            "\n文件索引　\(ms(s.indexing))\n媒体解码（\(s.count) 项）　\(ms(s.media))\n页面解析与校验（\(s.batches) 批）　\(ms(s.pages))"
        } ?? ""
        return """
        \(fileName) · \(pageCount) 页
        读取方式　\(cacheHit ? "使用上次导入缓存" : "读取原文件")\(detail)
        大图预览就绪　\(previewReady == nil ? "未使用" : ms(previewReady))
        文件读取与结构转换（含图片）　\(ms(readAndConvert + imagePreparation))
        \(nativeStats == nil ? "图片处理累计（与转换重叠）　"+ms(imagePreparation) : "读取模式　原生分批读取")
        安装文稿与恢复页码　\(ms(max(0, uiInstalledAt - requestedAt - readAndConvert - imagePreparation)))
        首屏图片解码与缓存读取　\(ms(displayImagePreparation))
        首屏绘制提交　\(ms(firstDraw))
        打开至全文可编辑　\(ms(readyAfterDraw))
        """
    }
}
