import Foundation
import CryptoKit
#if canImport(FoundationXML)
import FoundationXML
#endif

private typealias PartRelationships = [String: (type: String, path: String)]

enum PowerPointReadError: LocalizedError {
    case unavailable
    case legacy
    case protected
    case package
    case invalidPart(String)
    case missingPart(String)
    case limit(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "无法读取源文件。若文件位于云盘，请先下载到本机。"
        case .legacy: "这是旧式 .ppt 文件。请在 PowerPoint 中另存为 .pptx。"
        case .protected: "这是受保护或使用旧式容器的文件。请在 PowerPoint 中打开后另存一份无密码的 .pptx。"
        case .package: "这是无效或不完整的 PPTX 文件包。请重新下载，或在 PowerPoint 中另存副本。"
        case .invalidPart(let path): "无法解析 PPTX 部件「\(path)」。"
        case .missingPart(let path): "PPTX 缺少部件「\(path)」。"
        case .limit(let part): "导入「\(part)」时超过了安全读取上限。请将源课件拆成几份后重试。"
        }
    }
}

// XML trees and layout caches belong to individual readers. Only the immutable
// ZIP index, allocation limits, image identities and progress cross workers.
final class ImportStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.withLock { stopped = true } }
    var cancelled: Bool { lock.withLock { stopped } }
}

final class SlideBatch: @unchecked Sendable {
    let zip: PowerPointZipIndex
    let stop: ImportStop
    private let lock = NSLock()
    private let movieLock = NSLock()
    private var allowance: ImportAllowance
    private var fingerprints: [SHA256.Digest: UUID] = [:]
    private var movies: [String: Data?] = [:]
    private var completed = 0
    private var results: [Int:PowerPoint.ImportedDeck] = [:]
    private var failure: Error?
    init(_ zip: PowerPointZipIndex, _ allowance: ImportAllowance, _ stop: ImportStop) {
        self.zip = zip; self.allowance = allowance; self.stop = stop
    }
    func consume(_ count:Int,video:Bool) throws {
        try lock.withLock {
            guard allowance.available(maximum:count,video:video) == count else {
                throw PowerPointReadError.limit("课件资源累计大小")
            }
            allowance.consume(count,video:video)
        }
    }
    func imageID(_ digest:SHA256.Digest) -> UUID {
        lock.withLock {
            if let id = fingerprints[digest] { return id }
            let id = UUID()
            fingerprints[digest] = id
            return id
        }
    }
    func movie(_ path: String, load: () throws -> Data?) throws -> Data? {
        try movieLock.withLock {
            if let cached = movies[path] { return cached }
            let data = try load()
            movies[path] = data
            return data
        }
    }
    func advance(_ total:Int,_ progress:((Int,Int)->Void)?) {
        lock.withLock { completed += 1; progress?(completed,total) }
    }
    func save(_ i:Int,_ deck:PowerPoint.ImportedDeck) { lock.withLock { results[i] = deck } }
    func fail(_ error:Error) { lock.withLock { if failure == nil { failure = error } } }
    func joined(_ workers:Int,_ total:Int) throws -> PowerPoint.ImportedDeck {
        if let failure { throw failure }
        guard var deck = results[0]?.deck else { throw PowerPointReadError.package }
        for i in 1..<workers {
            guard let chunk = results[i] else { throw PowerPointReadError.package }
            deck.slides.append(contentsOf:chunk.deck.slides)
            deck.images.merge(chunk.deck.images) { old,_ in old }
        }
        guard deck.slides.count == total else { throw PowerPointReadError.package }
        return PowerPoint.ImportedDeck(deck:try deck.validated(),totalPages:total)
    }
}

extension PowerPoint {
    static let maxImportedSlides = 5_000
    static let maxNonVideoReadBytes = 1_536 * 1024 * 1024

    struct ImportedDeck {
        let deck: Deck
        let totalPages: Int
    }

    static func read(_ url: URL, fontAvailable: ((String) -> Bool)? = nil,
                     progress: ((Int, Int) -> Void)? = nil,
                     useIndexedArchive: Bool = true,
                     coverOnly: Bool = false,
                     preferredIndex: Int = 0,
                     firstPage: ((Slide, [UUID: Data], SlideCanvas) -> Void)? = nil,
                     parallelOpen: ImportStop? = nil,
                     batch: SlideBatch? = nil, pages: Range<Int>? = nil,
                     prepareImage: (Data) -> Data?) throws -> ImportedDeck {
        try Task.checkCancellation()
        let archive = try PresentationArchive(url: url, useIndexedArchive: useIndexedArchive, batch: batch)
        let presentationPath = try archive.presentationPath()
        let root = try archive.xml(presentationPath)
        guard let size = root.child("sldSz"),
              let cx = size.number("cx"), let cy = size.number("cy"),
              (1...200_000_000).contains(cx), (1...200_000_000).contains(cy),
              let slideIDs = root.child("sldIdLst")?.children(named: "sldId"), !slideIDs.isEmpty else {
            throw PowerPointReadError.invalidPart(presentationPath)
        }
        guard slideIDs.count <= maxImportedSlides else {
            throw PowerPointReadError.limit("幻灯片数量（共 \(slideIDs.count) 页，最多 \(maxImportedSlides) 页）")
        }
        if batch == nil { progress?(0, slideIDs.count) }
        if let stop = parallelOpen, !coverOnly, slideIDs.count >= 300, let zip = archive.zip {
            let total = slideIDs.count
            let workers = min(4,max(2,ProcessInfo.processInfo.activeProcessorCount / 2))
            let group = SlideBatch(zip,archive.allowance,stop)
            let first = slideIDs.indices.contains(preferredIndex) ? preferredIndex : 0
            DispatchQueue.concurrentPerform(iterations:workers) { i in
                let range = (i*total/workers)..<((i+1)*total/workers)
                do {
                    let result = try read(url,fontAvailable:fontAvailable,progress:progress,
                        preferredIndex:first,firstPage:range.contains(first) ? firstPage : nil,
                        batch:group,pages:range,prepareImage:prepareImage)
                    group.save(i,result)
                } catch { group.fail(error) }
            }
            try Task.checkCancellation()
            if stop.cancelled { throw CancellationError() }
            do { return try group.joined(workers,total) }
            catch {
                // A malformed range can contain only placeholders. Retry in document order.
                return try read(url,fontAvailable:fontAvailable,progress:progress,preferredIndex:first,
                                firstPage:firstPage,prepareImage:prepareImage)
            }
        }
        let factor = min(1 / 12_700.0, 2000 / max(cx, cy))
        let canvas = SlideCanvas(width: cx * factor, height: cy * factor)
        guard canvas.isValid else { throw PowerPointReadError.invalidPart(presentationPath) }
        let rootLinks = try archive.links(from: presentationPath)
        var draft = Deck(slides: [], importedTitle: url.deletingPathExtension().lastPathComponent, canvas: canvas)
        var fingerprints: [SHA256.Digest: UUID] = [:]
        var imageIDs: [String: UUID] = [:]
        let source = url.lastPathComponent

        let defaults = root.child("defaultTextStyle")
        var fontChecks: [String: Bool] = [:]
        func missingFont(_ name: String) -> Bool {
            guard let fontAvailable else { return false }
            if let available = fontChecks[name] { return !available }
            let available = fontAvailable(name)
            fontChecks[name] = available
            return !available
        }
        // Keep inherited nodes alive for the duration of this import. Cache only
        // static shapes from a known layout, never slide content or dynamic fields.
        struct DecorationKey: Hashable {
            let layout: String
            let source: String
            let node: ObjectIdentifier
        }
        var decorations: [DecorationKey: (node: XMLElement, objects: [SlideObject])] = [:]
        var readableSlides = 0
        func readSlide(_ index: Int, _ slideID: XMLElement) throws {
            try Task.checkCancellation()
            if batch?.stop.cancelled == true { throw CancellationError() }
            defer {
                if let batch { batch.advance(slideIDs.count,progress) }
                else { progress?(draft.slides.count, slideIDs.count) }
            }
            var diagnostics: [ImportDiagnostic] = []
            func note(_ kind: ImportDiagnostic.Kind, _ detail: String, object: UUID? = nil,
                      impact: ImportDiagnostic.Impact? = nil) {
                var diagnostic = ImportDiagnostic(kind: kind, detail: detail, objectID: object)
                diagnostic.recordedImpact = impact ?? diagnostic.impact
                if !diagnostics.contains(diagnostic) { diagnostics.append(diagnostic) }
            }
            let xml: XMLElement
            let content: XMLElement
            let objects: XMLElement
            let path: String
            do {
                guard let relation = slideID.officeRelationship("id"), let target = rootLinks[relation]?.path else {
                    throw PowerPointReadError.missingPart("第 \(index + 1) 页的幻灯片关系")
                }
                path = target
                xml = try archive.xml(path)
                guard let common = xml.child("cSld"), let tree = common.child("spTree") else {
                    throw PowerPointReadError.invalidPart(path)
                }
                content = common
                objects = tree
            } catch {
                try Task.checkCancellation()
                if slideIDs.count == 1 { throw error }
                let warning = "无法转换源第 \(index + 1) 页：\(error.localizedDescription)"
                note(.unsupported, warning, impact: .pageUnavailable)
                var placeholder = Slide.titleSlide("源第 \(index + 1) 页未转换", subtitle: error.localizedDescription)
                placeholder.hiddenInShow = true
                placeholder.importReport = SlideImportReport(sourceName: source, sourcePage: index + 1, diagnostics: diagnostics)
                draft.slides.append(placeholder)
                return
            }
            readableSlides += 1
            let links = try archive.recover({ try archive.links(from: path, optional: true) }, fallback: [:]) {
                note(.unsupported, "本页部分资源关系无法读取：\($0.localizedDescription)")
            }
            var context = PowerPointLayout(defaults: defaults)
            if let path = links.values.first(where: { $0.type == "slideLayout" })?.path {
                context = try archive.recover({ try archive.layout(at: path, defaults: context.defaults) }, fallback: context) {
                    note(.geometry, "版式或主题无法读取：\($0.localizedDescription)")
                }
            }
            context.slideMapping = xml.child("clrMapOvr")?.child("overrideClrMapping")
            let background = content.child("bg") ?? context.layout?.child("cSld")?.child("bg") ??
                context.master?.child("cSld")?.child("bg")
            let reference = background?.child("bgRef")
            let themeFills = context.theme?.child("themeElements")?.child("fmtScheme")?.child("bgFillStyleLst")?.elementChildren ?? []
            let styleIndex = Int(min(10000, max(0, reference?.number("idx") ?? 0))) - 1001
            let themeFill = themeFills.indices.contains(styleIndex) ? themeFills[styleIndex] : nil
            let bgPr = background?.child("bgPr")
            let backgroundColor = bgPr.flatMap { context.color($0) } ??
                reference?.elementChildren.first.flatMap { context.resolvedColor($0) }
            var slide = Slide(background: backgroundColor ?? "FFFFFF")
            slide.sourcePart = path
            if ["0", "false"].contains(xml.value("show") ?? "") { slide.hiddenInShow = true }
            if factor < 1 / 12_700.0 { note(.canvas, "源页面超过尺寸上限，已等比缩小。") }
            slide.gradient = SlideGradient(bgPr?.child("gradFill") ?? (themeFill?.localName == "gradFill" ? themeFill : nil), context: context)
            if let blip = bgPr?.child("blipFill")?.child("blip"), let ref = blip.officeRelationship("embed") {
                let inheritedPath = context.layout?.child("cSld")?.child("bg") != nil ? context.layoutPath : context.masterPath
                let resources: PartRelationships
                if content.child("bg") == nil, let inheritedPath {
                    resources = try archive.recover({ try archive.inheritedLinks(from: inheritedPath) }, fallback: [:]) {
                        note(.background, $0.localizedDescription)
                    }
                } else { resources = links }
                if let resource = resources[ref], resource.type == "image" {
                    if imageIDs[resource.path] == nil {
                        let bytes = try archive.recover({ try archive.part(resource.path, maximum: 48 << 20) }, fallback: nil) {
                            note(.background, $0.localizedDescription)
                        }
                        if let bytes, let image = prepareImage(bytes) {
                            let hash = SHA256.hash(data: image)
                            let id = fingerprints[hash] ?? batch?.imageID(hash) ?? UUID()
                            fingerprints[hash] = id
                            imageIDs[resource.path] = id
                            draft.images[id] = image
                        }
                    }
                    if let id = imageIDs[resource.path] {
                        let image = SlideObject(kind: .image, x: 0, y: 0, width: canvas.width, height: canvas.height,
                                                imageID: id, decorationSource: .layout, locked: true, objectName: "页面背景")
                        slide.objects.append(image)
                    }
                }
            }
            if background != nil && backgroundColor == nil && slide.gradient == nil && slide.objects.isEmpty {
                note(.background, "背景资源或特殊填充暂时无法显示，原件保留。")
            }
            if let notes = links.values.first(where: { $0.type == "notesSlide" }) {
                slide.notesPart = notes.path
                slide.speakerNotes = try archive.recover({
                    let notesXML = try archive.xml(notes.path)
                    let shapes = notesXML.child("cSld")?.child("spTree")?.children(named: "sp") ?? []
                    return shapes.first(where: { $0.placeholderType == "body" })?.child("txBody")?.plainText ?? ""
                }, fallback: "") { note(.unsupported, "讲稿无法读取：\($0.localizedDescription)") }
            }

            typealias Layer = (tree: XMLElement, links: PartRelationships, source: SlideObject.DecorationSource?)
            var layers: [Layer] = []
            func addLayer(_ part: XMLElement?, path: String?, source: SlideObject.DecorationSource) throws {
                guard let tree = part?.child("cSld")?.child("spTree"), let path else { return }
                let resources = try archive.recover({ try archive.inheritedLinks(from: path) }, fallback: [:]) {
                    note(.unsupported, "\(source.title)部分资源关系无法读取：\($0.localizedDescription)")
                }
                layers.append((tree, resources, source))
            }
            let showMaster = !xml.hidesPowerPointMasterShapes && context.layout?.hidesPowerPointMasterShapes != true
            if showMaster { try addLayer(context.master, path: context.masterPath, source: .master) }
            try addLayer(context.layout, path: context.layoutPath, source: .layout)
            layers.append((objects, links, nil))

            let inheritedFooter = [context.layout, context.master].compactMap { $0?.child("hf")?.value("ftr") }.first
            let pagePlaceholders = Set(objects.elementChildren.compactMap(\.placeholderType))
            let hasSlideFooter = pagePlaceholders.contains("ftr")
            let layoutFooter = context.layout?.child("cSld")?.child("spTree")?
                .elementChildren.first { $0.placeholderType == "ftr" }
            var importedObjects: [(element: XMLElement, coordinates: PowerPointGroup, layer: Layer, group: UUID?)] = []
            for layer in layers {
                let objects = try PowerPointGroup.objects(in: layer.tree) { note($0, $1) }
                importedObjects += objects.map { ($0.element, $0.coordinates, layer, $0.group) }
            }
            var shapesBySourceID: [String: UUID] = [:]
            var connectorTargets: [(UUID, String?, Int?, String?, Int?)] = []
            for (element, coordinates, layer, group) in importedObjects {
                let prefix = layer.source?.rawValue ?? "slide"
                func scopedID(_ raw: String?) -> String? { raw.map { prefix + ":" + $0 } }
                let inheritedType = layer.source == nil ? nil : element.placeholderType
                let isInheritedFooter = inheritedType == "ftr"
                if let type = inheritedType {
                    if ["sldNum","dt"].contains(type) {
                        let enabled = [context.layout, context.master].compactMap { $0?.child("hf")?.value(type) }.first
                        let onPage = pagePlaceholders.contains(type)
                        let onLayout = context.layout?.child("cSld")?.child("spTree")?.elementChildren.contains { $0.placeholderType == type } == true
                        guard !onPage, layer.source == .layout || !onLayout,
                              ["1","true"].contains(enabled ?? "") || (layer.source == .layout && enabled == nil && element.child("txBody")?.children(named: "p").contains(where: { $0.child("fld") != nil }) == true) else { continue }
                    } else {
                        guard isInheritedFooter, !hasSlideFooter, ["1", "true"].contains(inheritedFooter ?? ""),
                              layer.source == .layout || layoutFooter == nil else { continue }
                    }
                }
                var reusable: DecorationKey?
                if layer.source != nil, inheritedType == nil, context.slideMapping == nil,
                   let layout = context.layoutPath, element.localName == "pic" || element.localName == "sp" {
                    let key = DecorationKey(layout: layout, source: prefix, node: ObjectIdentifier(element))
                    if let cached = decorations[key] {
                        for var copy in cached.objects {
                            copy.id = UUID()
                            copy.groupID = group
                            if copy.kind == .rectangle, let id = scopedID(copy.sourceShapeID),
                               ["rect", "roundRect", "ellipse", "diamond"].contains(element.child("spPr")?.child("prstGeom")?.value("prst") ?? "rect") {
                                shapesBySourceID[id] = copy.id
                            }
                            slide.objects.append(copy)
                        }
                        continue
                    }
                    reusable = key
                }
                let priorCount = slide.objects.count
                let priorIssues = diagnostics.count
                defer {
                    if let key = reusable, decorations.count < 4096, diagnostics.count == priorIssues,
                       slide.objects.count > priorCount {
                        let added = slide.objects[priorCount...]
                        if added.allSatisfy({ $0.connector == nil && $0.movie == nil }),
                           element.child("spPr")?.child("xfrm")?.child("off") != nil,
                           element.child("spPr")?.child("xfrm")?.child("ext") != nil {
                            decorations[key] = (element, Array(added))
                        }
                    }
                }
                func append(_ object: SlideObject) {
                    var editable = object
                    coordinates.orient(&editable, unit: factor)
                    editable.decorationSource = layer.source
                    editable.groupID = group
                    editable.sourceShapeID = element.powerPointObjectID
                    if group != nil {
                        var parent = element.parent as? XMLElement
                        var ids = [String]()
                        while let node = parent, node.localName == "grpSp", ids.count < 32 {
                            ids.insert(node.powerPointObjectID ?? "?", at: 0)
                            parent = node.parent as? XMLElement
                        }
                        editable.sourceGroups = ids
                    }
                    if editable.kind == .rectangle,
                       ["rect", "roundRect", "ellipse", "diamond"].contains(element.child("spPr")?.child("prstGeom")?.value("prst") ?? "rect"),
                       let id = scopedID(element.powerPointObjectID) {
                        shapesBySourceID[id] = editable.id
                    }
                    slide.objects.append(editable)
                }

                try Task.checkCancellation()
                let name = element.localName ?? ""
                let label = element.powerPointLabel
                let preset = element.child("spPr")?.child("prstGeom")?.value("prst")
                if name == "cxnSp" || (name == "sp" && ["line", "lineInv"].contains(preset ?? "")) {
                    if let imported = ImportedConnector(element, context: context, unit: factor, coordinates: coordinates) {
                        append(imported.object)
                        let links = element.child("nvCxnSpPr")?.child("cNvCxnSpPr")
                        let start = links?.child("stCxn")
                        let end = links?.child("endCxn")
                        if start != nil || end != nil {
                            connectorTargets.append((imported.object.id, scopedID(start?.value("id")),
                                start?.value("idx").flatMap(Int.init), scopedID(end?.value("id")),
                                end?.value("idx").flatMap(Int.init)))
                        }
                        for warning in imported.warnings {
                            note(.geometry, "连接线「\(label)」\(warning)", object: imported.object.id)
                        }
                    } else {
                        note(.unsupported, "连接线「\(label)」的路径、尺寸或线条样式无法转换。")
                    }
                    continue
                }
                if name == "graphicFrame", let table = element.child("graphic")?.child("graphicData")?.child("tbl") {
                    if let imported = ImportedTable(table, transform: element.child("xfrm"), context: context, unit: factor, coordinates: coordinates) {
                        append(imported.object)
                        for warning in imported.warnings {
                            note(.unsupported, "表格「\(label)」\(warning)", object: imported.object.id, impact: .appearance)
                        }
                    } else {
                        note(.unsupported, "表格「\(label)」的尺寸或合并结构无法转换。")
                    }
                    continue
                }
                guard name == "sp" || name == "pic" else {
                    let data = element.child("graphic")?.child("graphicData")
                    let chart = data?.child("chart")
                    let diagram = data?.child("relIds")
                    let type = chart != nil ? "图表" : diagram != nil ? "SmartArt" : "对象"
                    let xf = element.child("xfrm") ?? element.child("spPr")?.child("xfrm")
                    let origin = xf?.child("off"), extent = xf?.child("ext")
                    if let x = origin?.number("x"), let y = origin?.number("y"),
                       let w = extent?.number("cx"), let h = extent?.number("cy"),
                       let frame = coordinates.frame(x: x, y: y, width: w, height: h, unit: factor) {
                        var captions = [String]()
                        let ref = chart?.officeRelationship("id") ?? diagram?.officeRelationship("dm")
                        if let ref, let target = layer.links[ref], ["chart","diagramData"].contains(target.type) {
                            let root = try archive.recover({ try archive.xml(target.path) as XMLElement? }, fallback: nil) { _ in }
                            func collect(_ node: XMLElement, depth: Int) {
                                guard depth < 24, captions.count < 10 else { return }
                                if ["t","v"].contains(node.localName ?? ""), let value = node.stringValue,
                                   !value.isEmpty { captions.append(String(value.prefix(48))) }
                                for child in node.elementChildren where captions.count < 10 { collect(child, depth: depth + 1) }
                            }
                            if let root { collect(root, depth: 0) }
                        }
                        let summary = captions.isEmpty ? "请在 PowerPoint 查看原对象" : captions.joined(separator: " · ")
                        var preview = SlideObject(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height,
                            text: "〔\(type) · \(label)〕\n" + summary, fontSize: min(22, max(8, frame.height / 6)),
                            color: "52627A", locked: true, objectName: label)
                        preview.sourcePreview = true
                        append(preview)
                        note(.unsupported, "\(type)「\(label)」仅显示摘要或占位文字，原始对象保存在源包中。", object: preview.id)
                    } else { note(.unsupported, "\(type)「\(label)」缺少可定位的预览。") }
                    continue
                }

                let ancestry = context.inheritance(for: element)
                let properties = element.child("spPr")
                let transform = ancestry.lazy.compactMap { $0.child("spPr")?.child("xfrm") }
                    .first { $0.child("off") != nil && $0.child("ext") != nil }
                let origin = transform?.child("off")
                let extent = transform?.child("ext")
                var object = SlideObject()
                let hasGeometry: Bool
                if let x = origin?.number("x"), let y = origin?.number("y"),
                   let width = extent?.number("cx"), let height = extent?.number("cy"),
                   let frame = coordinates.frame(x: x, y: y, width: width, height: height, unit: factor) {
                    object.x = frame.minX
                    object.y = frame.minY
                    object.width = frame.width
                    object.height = frame.height
                    hasGeometry = true
                } else {
                    object.y = slide.objects.isEmpty ? 72 : min(390, 72 + Double(slide.objects.count) * 112)
                    object.height = slide.objects.isEmpty ? 100 : 140
                    hasGeometry = false
                }
                if name != "pic", let transform, transform.hasPowerPointReorientation {
                    object.pictureAppearance = PictureAppearance(angle: ((transform.number("rot") ?? 0) / 60000).truncatingRemainder(dividingBy: 360),
                        flipHorizontal: transform.powerPointFlag("flipH"), flipVertical: transform.powerPointFlag("flipV"))
                }

                if name == "pic" {
                    let blip = element.child("blipFill")?.child("blip")
                    guard let ref = blip?.officeRelationship("embed"),
                          let imageLink = layer.links[ref], imageLink.type == "image" else {
                        note(.image, "「\(label)」没有可读取的嵌入图片。")
                        continue
                    }
                    let imagePath = imageLink.path
                    if imageIDs[imagePath] == nil {
                        let imageData = try archive.recover({
                            try archive.part(imagePath, maximum: 48 * 1024 * 1024)
                        }, fallback: nil) { note(.image, "第 \(index + 1) 页图片 \(label) 无法读取：\($0.localizedDescription)") }
                        guard let bytes = imageData,
                              let png = prepareImage(bytes) else {
                            note(.image, "「\(label)」的图片无法解码。")
                            continue
                        }
                        let hash = SHA256.hash(data: png)
                        let id = fingerprints[hash] ?? batch?.imageID(hash) ?? UUID()
                        imageIDs[imagePath] = id
                        if fingerprints[hash] == nil {
                            fingerprints[hash] = id
                            draft.images[id] = png
                        }
                    }
                    object.kind = .image
                    object.imageID = imageIDs[imagePath]
                    if let mask = element.child("spPr")?.child("prstGeom")?.value("prst"),
                       ["ellipse","roundRect","diamond"].contains(mask) { object.presetShape = mask }
                    if let video = element.child("nvPicPr")?.child("nvPr")?.child("videoFile") ?? element.child("nvPicPr")?.child("nvPr")?.child("audioFile") {
                        if let ref = video.officeRelationship("link"), let link = layer.links[ref],
                           ["audio","video"].contains(link.type),
                           let format = SlideMovie.Format(rawValue: (link.path as NSString).pathExtension.lowercased()),
                           let bytes = try archive.recover({
                               try archive.movie(link.path)
                           }, fallback: nil, report: { error in
                               note(.image, "第 \(index + 1) 页视频 \(label)：\(error.localizedDescription)")
                           }), !bytes.isEmpty {
                            object.movie = SlideMovie(format: format, bytes: bytes)
                            object.objectName = (format.audio ? "音频 · " : "视频 · ") + label
                        } else {
                            note(.image, "「\(label)」的视频为外链、格式不支持或超出导入限制（单个 1 GB，视频合计 4 GB），仅保留封面。")
                        }
                    }
                    let angle = (transform?.number("rot") ?? 0) / 60_000
                    let rawOpacity = blip?.child("alphaModFix")
                    var opacity = 1.0
                    if let amount = rawOpacity?.number("amt") {
                        opacity = min(1, max(0, amount / 100_000))
                    } else if let percent = rawOpacity?.value("amt"), percent.hasSuffix("%"),
                              let amount = Double(percent.dropLast()), amount.isFinite {
                        opacity = min(1, max(0, amount / 100))
                    }
                    let normalizedAngle = (angle + 180).truncatingRemainder(dividingBy: 360)
                    var picture = PictureAppearance(angle: (normalizedAngle + 360).truncatingRemainder(dividingBy: 360) - 180,
                                                    opacity: opacity, flipHorizontal: transform?.powerPointFlag("flipH") == true,
                                                    flipVertical: transform?.powerPointFlag("flipV") == true)
                    if angle.truncatingRemainder(dividingBy: 180) != 0,
                       abs(coordinates.scaleX - coordinates.scaleY) > max(coordinates.scaleX, coordinates.scaleY) * 0.001 {
                        note(.geometry, "「\(label)」在非等比组合中的旋转效果已近似转换。", object: object.id)
                    }
                    if let lum = blip?.child("lum") {
                        picture.brightness = lum.number("bright").map { min(1, max(-1, $0 / 100000)) }
                        picture.contrast = lum.number("contrast").map { min(1, max(-1, $0 / 100000)) }
                    }
                    if picture != PictureAppearance() { object.pictureAppearance = picture }
                    if blip?.elementChildren.contains(where: { ["alphaBiLevel", "alphaInv", "alphaRepl", "alphaMod"].contains($0.localName ?? "") }) == true {
                        note(.image, "「\(label)」的特殊透明效果已简化。", object: object.id, impact: .appearance)
                    }
                    if !hasGeometry { note(.geometry, "「\(label)」使用了默认位置。", object: object.id) }
                    if let crop = element.child("blipFill")?.child("srcRect") {
                        func edge(_ name: String) -> Double {
                            if let points = crop.number(name) { return points / 100_000 }
                            let value = crop.value(name) ?? ""
                            if value.isEmpty { return 0 }
                            return value.hasSuffix("%") ? (Double(value.dropLast()) ?? .nan) / 100 : .nan
                        }
                        let area = PictureCrop(left: edge("l"), top: edge("t"), right: edge("r"), bottom: edge("b"))
                        if area.isValid {
                            if area != PictureCrop() { object.pictureCrop = area }
                        } else {
                            note(.crop, "「\(label)」的留白或特殊裁剪未保留，已显示原图。", object: object.id)
                        }
                    }
                    append(object)
                    continue
                }

                let localBody = element.child("txBody")
                let textBody = isInheritedFooter && localBody?.plainText.isEmpty != false
                    ? ancestry.dropFirst().compactMap { $0.child("txBody") }.first(where: { !$0.plainText.isEmpty })
                    : localBody
                let authoredText = textBody?.text(softBreak: "\u{2028}") ?? ""
                var text = authoredText
                if element.placeholderType == "sldNum" {
                    text = String(index + Int(min(1_000_000, max(0, root.number("firstSlideNum") ?? 1))))
                }
                if element.placeholderType == "dt" && (text.isEmpty || text == "‹日期/时间›") {
                    text = Date().formatted(date: .numeric, time: .omitted)
                }
                var fill = properties.flatMap { context.color($0) }
                if fill == nil, properties?.child("noFill") == nil,
                   let ref = element.child("style")?.child("fillRef"), (ref.number("idx") ?? 0) > 0,
                   let color = ref.elementChildren.first { fill = context.resolvedColor(color) }
                let line = properties?.child("ln")
                let stroke = line.flatMap { context.color($0) }
                let strokeDash = line?.child("prstDash")?.value("val")
                    .flatMap(SlideConnector.Dash.init(rawValue:))
                    .flatMap { $0 == .solid ? nil : $0 }
                let parsedCornerRadius: Double? = {
                    guard preset == "roundRect",
                          let gd = properties?.child("prstGeom")?.child("avLst")?.children(named: "gd").first(where: { $0.value("name") == "adj" }),
                          let fmla = gd.value("fmla")?.trimmingCharacters(in: .whitespaces),
                          fmla.hasPrefix("val ") else { return nil }
                    let rawText = fmla.dropFirst(4).trimmingCharacters(in: .whitespaces)
                    guard let raw = Double(rawText), raw.isFinite else { return nil }
                    return min(0.5, max(0, raw / 100_000))
                }()
                guard !text.isEmpty || fill != nil || stroke != nil else {
                    if element.placeholder == nil { note(.unsupported, "「\(label)」的形状或效果未转换。") }
                    continue
                }
                if !hasGeometry {
                    note(element.placeholder != nil ? .placeholder : .geometry,
                         "「\(label)」使用了默认位置。", object: object.id)
                }
                if (preset != nil && !OfficeDrawing.shapes.contains(preset ?? "")) ||
                    properties?.child("gradFill") != nil || properties?.child("custGeom") != nil ||
                    (fill == nil && (element.child("style")?.child("fillRef")?.number("idx") ?? 0) > 0) {
                    note(.geometry, "「\(label)」的形状、边框或填充已简化。", object: object.id)
                }
                let isTextBox = element.child("nvSpPr")?.child("cNvSpPr")?.value("txBox") == "1"
                let combineShapeText = (fill != nil || stroke != nil) && textBody != nil && !text.isEmpty && !isTextBox && element.placeholder == nil && object.decorationSource == nil
                if (fill != nil || stroke != nil) && !combineShapeText {
                    var background = object
                    if let preset, preset != "rect", OfficeDrawing.shapes.contains(preset) { background.presetShape = preset }
                    background.cornerRadius = parsedCornerRadius
                    if let stroke {
                        background.outline = ImportedBorder(
                            color: stroke,
                            width: min(100, max(0, (line?.number("w") ?? 12700) * factor)),
                            dash: strokeDash
                        )
                    }
                    if fill == nil { background.hollow = true }
                    if !text.isEmpty { background.id = UUID() }
                    background.kind = .rectangle
                    background.color = fill ?? "FFFFFF"
                    append(background)
                }
                if let textBody, !text.isEmpty {
                    let imported = ImportedText(body: textBody, shape: element, ancestry: ancestry,
                                                context: context, unit: factor * coordinates.textScale, frame: object.frame)
                    object.text = text
                    let type = ancestry.dropFirst().first?.placeholderType ?? element.placeholderType
                    let defaultSize = type == "ftr" ? 12.0 : ["title", "ctrTitle"].contains(type ?? "") ? 46.0 : 30.0
                    object.fontSize = imported.size ?? min(200, max(8, defaultSize * coordinates.textScale))
                    object.bold = imported.bold
                    object.color = imported.color
                    object.textLayout = imported.layout
                    if let body = textBody.child("bodyPr") {
                        let count = Int(body.value("numCol") ?? "1") ?? 1
                        let upright = body.value("vert") == "eaVert"
                        if upright || (2...3).contains(count) {
                            let gap = min(200, max(0, (body.number("spcCol") ?? 0) * factor))
                            object.typeOptions = AcademicType(columns: upright ? 1 : count, gap: gap, vertical: upright)
                        } else if count > 3 {
                            note(.text, "多于三栏的文字按单栏显示。", object: object.id)
                        }
                    }
                    if text == authoredText, let first = imported.runs.first,
                       first.baseline != 0 || first.characterStyle != nil || imported.runs.contains(where: { !$0.matchesStyle(first) }) {
                        object.textRuns = imported.runs
                    }
                    if textBody.child("bodyPr")?.child("normAutofit") != nil {
                        object = SlideText.fitImported(object)
                    }
                    let fonts = Set(imported.runs.compactMap(\.fontName)).sorted()
                    for font in fonts where missingFont(font) {
                        note(.font, "「\(label)」使用了本机缺少的字体「\(font)」，显示时使用可用的替代字体。", object: object.id)
                    }
                    if imported.mixed {
                        note(.text, "「\(label)」的局部字体、字号、颜色或文字效果已统一或简化。", object: object.id)
                    }
                    if imported.approximateParagraph {
                        note(.paragraph, "「\(label)」的特殊段落格式、自动缩放或编号已简化。", object: object.id)
                    }
                    if combineShapeText {
                        let textRender = object
                        var combined = object
                        combined.kind = .rectangle
                        if let preset, preset != "rect", OfficeDrawing.shapes.contains(preset) { combined.presetShape = preset }
                        combined.cornerRadius = parsedCornerRadius
                        if let stroke {
                            combined.outline = ImportedBorder(
                                color: stroke,
                                width: min(100, max(0, (line?.number("w") ?? 12700) * factor)),
                                dash: strokeDash
                            )
                        }
                        if fill == nil { combined.hollow = true }
                        combined.color = fill ?? "FFFFFF"
                        combined.syncFromTextRenderObject(textRender)
                        append(combined)
                    } else {
                        append(object)
                    }
                }
            }
            let connectorIndices = connectorTargets.isEmpty ? [:] :
                Dictionary(uniqueKeysWithValues: slide.objects.enumerated().map { ($0.element.id, $0.offset) })
            for (connector, startID, startEdge, endID, endEdge) in connectorTargets {
                guard let index = connectorIndices[connector] else { continue }
                func attachment(_ key: String?, _ raw: Int?) -> SlideConnector.Attachment? {
                    guard let key, let target = shapesBySourceID[key],
                          let raw, let edge = SlideConnector.Attachment.Edge(rawValue: raw) else { return nil }
                    return .init(objectID: target, edge: edge)
                }
                let start = attachment(startID, startEdge)
                let end = attachment(endID, endEdge)
                slide.objects[index].connector?.startAttachment = start
                slide.objects[index].connector?.endAttachment = end
                if (startID != nil && start == nil) || (endID != nil && end == nil) {
                    note(.geometry, "部分连接端点无法绑定到可编辑矩形，已保留为自由端点。", object: connector)
                }
            }
            slide.resolveConnectorAttachments()
            if xml.child("timing") != nil || xml.child("transition") != nil {
                if let cut = xml.child("transition") {
                    if cut.child("fade") != nil { slide.cut = .dissolve }
                    else if cut.child("push") != nil { slide.cut = .push }
                    else if cut.child("wipe") != nil { slide.cut = .wipe }
                }
                if let timing = xml.child("timing"),
                   let nodes = try? timing.nodes(forXPath: ".//*[local-name()='cTn' and @nodeType='clickEffect' and @presetID='1']") {
                    for (order,node) in nodes.enumerated() {
                        guard let effect = node as? XMLElement,
                              let change = effect.child("childTnLst")?.child("set"),
                              let behavior = change.child("cBhvr"),
                              behavior.child("attrNameLst")?.child("attrName")?.stringValue == "style.visibility",
                              let target = behavior.child("tgtEl")?.child("spTgt"), target.elementChildren.isEmpty,
                              let id = target.unqualifiedAttribute("spid")?.stringValue,
                              let i = slide.objects.firstIndex(where:{$0.sourceShapeID == id && $0.buildEffect == nil}),
                              let value = change.child("to")?.child("strVal")?.unqualifiedAttribute("val")?.stringValue,
                              value == "visible" || value == "hidden" else { continue }
                        let delay = effect.child("stCondLst")?.child("cond")?.number("delay") ?? 0
                        slide.objects[i].buildEffect = LectureEffect(kind:value == "visible" ? .appear : .vanish,order:order,delay:min(30,max(0,delay/1000)))
                    }
                }
                note(.timing, "支持基础转场与单击出现、消失。其他动画可能静态显示。")
            }
            slide.importReport = SlideImportReport(sourceName: source, sourcePage: index + 1, diagnostics: diagnostics)
            draft.slides.append(slide)
            if draft.slides.count == 1 && slideIDs.count >= 100 { firstPage?(slide, draft.images, canvas) }
        }
        let count = coverOnly ? 1 : slideIDs.count
        let range = pages ?? (0..<count)
        guard range.upperBound <= count else { throw PowerPointReadError.package }
        draft.slides.reserveCapacity(range.count)
        let priority = count >= 100 && range.contains(preferredIndex) ? preferredIndex : range.lowerBound
        try autoreleasepool { try readSlide(priority,slideIDs[priority]) }
        for index in range where index != priority {
            try autoreleasepool { try readSlide(index,slideIDs[index]) }
        }
        if priority != range.lowerBound {
            let first = draft.slides.removeFirst()
            draft.slides.insert(first,at:priority-range.lowerBound)
        }
        guard readableSlides > 0 else { throw PowerPointReadError.invalidPart("未找到可读取的幻灯片") }
        return ImportedDeck(deck: try draft.validated(), totalPages: slideIDs.count)
    }
}

private enum OfficeNamespace {
    static let relationships = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships",
        "http://purl.oclc.org/ooxml/officeDocument/relationships"
    ]
}

struct ImportAllowance {
    private var remaining = PowerPoint.maxNonVideoReadBytes
    private var videoRemaining = 4 * SlideMovie.maxBytes

    func available(maximum: Int, video: Bool) -> Int {
        min(maximum, video ? videoRemaining : remaining)
    }

    mutating func consume(_ bytes: Int, video: Bool) {
        if video { videoRemaining -= bytes } else { remaining -= bytes }
    }
}

private final class PresentationArchive {
    let url: URL
    private var layouts: [String: PowerPointLayout] = [:]
    private var inheritedParts: [String: XMLElement] = [:]
    private var inheritedRelationships: [String: PartRelationships] = [:]
    private(set) var allowance = ImportAllowance()
    private let batch: SlideBatch?
    private var movies: [String: Data] = [:]

    func movie(_ path: String) throws -> Data? {
        if let cached = movies[path] { return cached }
        let data: Data?
        if let batch {
            data = try batch.movie(path) {
                try part(path, maximum: SlideMovie.maxBytes, video: true).map { try LargeMedia.fileBacked($0) }
            }
        } else {
            data = try part(path, maximum: SlideMovie.maxBytes, video: true).map { try LargeMedia.fileBacked($0) }
        }
        movies[path] = data
        return data
    }

    let zip: PowerPointZipIndex?

    init(url: URL, useIndexedArchive: Bool, batch:SlideBatch? = nil) throws {
        self.batch = batch
        self.url = url
        if url.pathExtension.lowercased() == "ppt" { throw PowerPointReadError.legacy }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw PowerPointReadError.unavailable }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 8) else { throw PowerPointReadError.unavailable }
        if prefix == Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) {
            throw PowerPointReadError.protected
        }
        guard prefix.starts(with: [0x50, 0x4B, 0x03, 0x04]) else { throw PowerPointReadError.package }
        zip = batch?.zip ?? (useIndexedArchive ? PowerPointZipIndex(url: url) : nil)
    }

    func presentationPath() throws -> String {
        let entries = try links(from: "")
        guard let path = entries.values.first(where: { $0.type == "officeDocument" })?.path else {
            throw PowerPointReadError.missingPart("根关系中的演示文稿")
        }
        return path
    }

    func recover<T>(_ read: () throws -> T, fallback: T, report: (Error) -> Void) throws -> T {
        do { return try read() }
        catch {
            try Task.checkCancellation()
            report(error)
            return fallback
        }
    }

    func layout(at path: String, defaults: XMLElement?) throws -> PowerPointLayout {
        if let existing = layouts[path] { return existing }
        var result = PowerPointLayout(defaults: defaults)
        result.layout = try inheritedPart(path)
        result.layoutPath = path
        if let path = try inheritedLinks(from: path).values.first(where: { $0.type == "slideMaster" })?.path {
            result.master = try inheritedPart(path)
            result.masterPath = path
            if let theme = try inheritedLinks(from: path).values.first(where: { $0.type == "theme" })?.path {
                result.theme = try inheritedPart(theme)
            }
        }
        layouts[path] = result
        return result
    }

    func inheritedLinks(from path: String) throws -> PartRelationships {
        if let cached = inheritedRelationships[path] { return cached }
        let relationships = try links(from: path, optional: true)
        inheritedRelationships[path] = relationships
        return relationships
    }

    private func inheritedPart(_ path: String) throws -> XMLElement {
        if let existing = inheritedParts[path] { return existing }
        let part = try xml(path)
        inheritedParts[path] = part
        return part
    }

    func xml(_ path: String) throws -> XMLElement {
        guard let data = try part(path, maximum: 4 * 1024 * 1024) else {
            throw PowerPointReadError.invalidPart(path)
        }
        let document = try xmlDocument(data, path: path)
        guard let root = document.rootElement() else { throw PowerPointReadError.invalidPart(path) }
        // Transfer the root out of the temporary document without cloning every node.
        root.detach()
        return root
    }

    func links(from part: String, optional: Bool = false) throws -> PartRelationships {
        let location = part.split(separator: "/").map(String.init)
        let folder = Array(location.dropLast())
        let path = (folder + ["_rels", (location.last ?? "") + ".rels"]).joined(separator: "/")
        guard let data = try self.part(path, maximum: 4 * 1024 * 1024, optional: optional) else { return [:] }
        let document = try xmlDocument(data, path: path)
        var result: PartRelationships = [:]
        for item in document.rootElement()?.children(named: "Relationship") ?? [] {
            guard item.unqualifiedAttribute("TargetMode")?.stringValue != "External",
                  let id = item.unqualifiedAttribute("Id")?.stringValue,
                  let type = item.unqualifiedAttribute("Type")?.stringValue?.split(separator: "/").last,
                  let target = item.unqualifiedAttribute("Target")?.stringValue?.removingPercentEncoding else { continue }
            var resolved = target.hasPrefix("/") ? [] : folder
            var valid = true
            for segment in target.split(separator: "/") {
                if segment == "." { continue }
                if segment == ".." {
                    guard !resolved.isEmpty else { valid = false; break }
                    resolved.removeLast()
                } else {
                    resolved.append(String(segment))
                }
            }
            if valid && !resolved.isEmpty {
                result[id] = (String(type), resolved.joined(separator: "/"))
            }
        }
        return result
    }

    private func xmlDocument(_ data: Data, path: String) throws -> XMLDocument {
        let prefix = Array(data.prefix(4))
        let encoding: String.Encoding
        if prefix.starts(with: [0xFE, 0xFF]) || prefix.starts(with: [0xFF, 0xFE]) {
            encoding = .utf16
        } else if prefix.starts(with: [0x00, 0x3C]) {
            encoding = .utf16BigEndian
        } else if prefix.starts(with: [0x3C, 0x00]) {
            encoding = .utf16LittleEndian
        } else {
            encoding = .utf8
        }
        guard let text = String(data: data, encoding: encoding), !text.contains("\0"),
              !text.contains("<!DOCTYPE") else {
            throw PowerPointReadError.invalidPart(path)
        }
        // The input has already been decoded into Swift text; remove any old byte-encoding declaration.
        var xml = text
        if xml.first == "\u{FEFF}" { xml.removeFirst() }
        if xml.hasPrefix("<?xml "), let end = xml.range(of: "?>") { xml.removeSubrange(..<end.upperBound) }
        do { return try XMLDocument(data: Data(xml.utf8), options: [.nodeLoadExternalEntitiesNever]) }
        catch { throw PowerPointReadError.invalidPart(path) }
    }

    func part(_ path: String, maximum: Int, optional: Bool = false, video: Bool = false) throws -> Data? {
        let budget = allowance.available(maximum: maximum, video: video)
        func limitError() -> PowerPointReadError {
            let scope = budget < maximum ? (video ? "视频累计 4 GB" : "非视频累计 1.5 GB") : "单项 \(maximum / 1_048_576) MB"
            return .limit("\(path)（\(scope)，本次可读 \(budget) 字节）")
        }
        func consume(_ bytes: Int) throws {
            try batch?.consume(bytes,video:video)
            allowance.consume(bytes, video: video)
        }
        try Task.checkCancellation()
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "*?[]\\:#"))
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              !path.unicodeScalars.contains(where: forbidden.contains),
              !path.hasPrefix("-") else {
            throw PowerPointReadError.invalidPart(path)
        }
        if let zip, zip.supports(path) {
            let data: Data?
            do { data = try zip.part(path, maximum: budget, optional: optional) }
            catch PowerPointReadError.limit(_) { throw limitError() }
            try consume(data?.count ?? 0)
            return data
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let input = pipe.fileHandleForReading
        defer {
            if process.isRunning { process.terminate() }
            try? input.close()
            process.waitUntilExit()
        }
        var data = Data()
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard data.count + chunk.count <= budget else {
                throw limitError()
            }
            data.append(chunk)
        }
        process.waitUntilExit()
        if process.terminationStatus == 11 {
            if optional { return nil }
            throw PowerPointReadError.missingPart(path)
        }
        if [81, 82].contains(process.terminationStatus) { throw PowerPointReadError.protected }
        guard process.terminationStatus == 0 else { throw PowerPointReadError.invalidPart(path) }
        try consume(data.count)
        return data
    }
}

extension XMLElement {
    var hidesPowerPointMasterShapes: Bool { ["false", "0"].contains(value("showMasterSp") ?? "") }

    func officeRelationship(_ localName: String) -> String? {
        OfficeNamespace.relationships.lazy.compactMap {
            self.attribute(forLocalName: localName, uri: $0)?.stringValue
        }.first
    }

    var elementChildren: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }

    func children(named name: String) -> [XMLElement] { elementChildren.filter { $0.localName == name } }

    func child(_ name: String) -> XMLElement? {
        children?.first { $0 is XMLElement && $0.localName == name } as? XMLElement
    }

    func unqualifiedAttribute(_ name: String) -> XMLNode? {
        guard let attribute = attribute(forName: name), attribute.name == name else { return nil }
        return attribute
    }

    func number(_ name: String) -> Double? {
        guard let raw = unqualifiedAttribute(name)?.stringValue, let value = Double(raw), value.isFinite else { return nil }
        return value
    }

    var rgbFill: String? {
        guard let hex = child("solidFill")?.child("srgbClr")?.unqualifiedAttribute("val")?.stringValue,
              hex.count == 6, Int(hex, radix: 16) != nil else { return nil }
        return hex
    }

    var placeholderType: String? {
        placeholder.map {
            $0.unqualifiedAttribute("type")?.stringValue ?? "obj"
        }
    }

    var plainText: String { text(softBreak: "\n") }

    func text(softBreak: String) -> String {
        children(named: "p").map { paragraph in
            paragraph.elementChildren.map { item in
                if item.localName == "br" { return softBreak }
                return item.child("t")?.stringValue ?? ""
            }.joined()
        }.joined(separator: "\n")
    }
}
