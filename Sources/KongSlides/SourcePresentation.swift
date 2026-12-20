import Foundation

/// Source links are session-local. Opening a native document never follows an
/// arbitrary path supplied by that document.
struct SourcePresentation {
    let url: URL
    let stamp: NativeDocumentStamp
    let original: Deck

    struct Rebuild: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    func validateDestination(_ destination: URL) throws {
        let source = url.resolvingSymlinksInPath().standardizedFileURL
        let target = destination.resolvingSymlinksInPath().standardizedFileURL
        guard source != target, NativeDocumentStamp(at: target)?.inode != stamp.inode else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "请另选文件名，保留原始 PPTX。"])
        }
    }

    private func xml(_ data: Data) throws -> XMLDocument {
        guard let text = String(data: data, encoding: .utf8), !text.contains("<!DOCTYPE"), !text.contains("\0") else {
            throw Rebuild(reason: "此 XML 部件不能安全地局部修改。")
        }
        return try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
    }

    // Keep the original run nodes, hyperlink IDs and animation targets for ordinary edits.
    private func replacePlainText(_ body: XMLElement, before: String, after: String) -> Bool {
        guard body.text(softBreak: "\u{2028}") == before else { return false }
        let lines = after.components(separatedBy: "\n")
        let paragraphs = body.children(named: "p")
        guard lines.count == paragraphs.count else { return false }
        var updates = [(XMLElement, String)]()
        for (p, line) in zip(paragraphs, lines) {
            guard p.child("fld") == nil, p.child("br") == nil, !line.contains("\u{2028}") else { return false }
            let nodes = p.children(named: "r").compactMap { $0.child("t") }
            let old = nodes.map { $0.stringValue ?? "" }.joined()
            if old == line { continue }
            guard !nodes.isEmpty else { return false }
            let prefix = zip(old, line).prefix { $0 == $1 }.count
            let suffix = zip(old.dropFirst(prefix).reversed(), line.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
            var offset = 0
            var inserted = false
            for node in nodes {
                let value = node.stringValue ?? ""
                let end = offset + value.count
                var result = String(value.prefix(max(0, prefix - offset)))
                if !inserted && end >= prefix {
                    result += String(line.dropFirst(prefix).dropLast(suffix))
                    inserted = true
                }
                result += String(value.suffix(max(0, end - (old.count - suffix))))
                updates.append((node, result))
                offset = end
            }
        }
        for (node, value) in updates { node.stringValue = value }
        return body.text(softBreak: "\u{2028}") == after
    }

    private func patch(_ old: Slide, _ new: Slide, zip: PowerPointZipIndex, number: Int) throws -> [String: Data] {
        let unsupported = Rebuild(reason: "第 \(number) 页的结构或对象发生变化，无法保证原有动画和资源关系完整。")
        func read(_ name: String?) throws -> (String, XMLDocument, XMLElement) {
            guard let name, name.hasPrefix("ppt/"), name.hasSuffix(".xml"),
                  name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,47,95].contains($0) }),
                  !name.contains(".."), !name.contains("//"),
                  let bytes = try zip.part(name, maximum: 4 << 20, optional: false) else { throw unsupported }
            let doc = try xml(bytes)
            guard let tree = doc.rootElement()?.child("cSld")?.child("spTree") else { throw unsupported }
            return (name, doc, tree)
        }
        var edits = [String: Data]()
        var check = old
        if old.speakerNotes != new.speakerNotes {
            let (path, doc, tree) = try read(old.notesPart)
            guard let body = tree.children(named: "sp").first(where: { $0.placeholderType == "body" })?.child("txBody"),
                  replacePlainText(body, before: old.speakerNotes, after: new.speakerNotes) else { throw unsupported }
            edits[path] = doc.xmlData
            check.speakerNotes = new.speakerNotes
        }
        if old.objects != new.objects || old.isBackup != new.isBackup {
            let (path, doc, tree) = try read(old.sourcePart)
            if old.isBackup != new.isBackup, let root = doc.rootElement() {
                let value = new.isBackup ? "0" : "1"
                if let current = root.unqualifiedAttribute("show") { current.stringValue = value }
                else if let attribute = XMLNode.attribute(withName: "show", stringValue: value) as? XMLNode {
                    root.addAttribute(attribute)
                } else { throw unsupported }
            }
            guard old.objects.map(\.id) == new.objects.prefix(old.objects.count).map(\.id) else { throw unsupported }
            if new.objects.count > old.objects.count {
                let ids = try tree.nodes(forXPath: ".//*[local-name()='cNvPr']/@id")
                var next = ids.compactMap { $0.stringValue.flatMap(Int.init) }.max() ?? 1
                guard next < 1_000_000_000, doc.rootElement()?.namespace(forPrefix: "p") != nil,
                      doc.rootElement()?.namespace(forPrefix: "a") != nil else { throw unsupported }
                for extra in new.objects.dropFirst(old.objects.count) {
                    guard extra.groupID == nil, extra.kind == .text || extra.kind == .rectangle else { throw unsupported }
                    next += 1
                    let source = extra.kind == .text ? PowerPoint.textBox(extra, id: next) : PowerPoint.rectangle(extra, id: next)
                    let wrapped = "<root xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">\(source)</root>"
                    guard let inserted = try xml(Data(wrapped.utf8)).rootElement()?.child("sp")?.copy() as? XMLElement else { throw unsupported }
                    if let tail = tree.child("extLst") { tree.insertChild(inserted, at: tail.index) }
                    else { tree.addChild(inserted) }
                }
            }
            let shapes = try PowerPointGroup.objects(in: tree) { _, _ in }
            for (a, b) in Swift.zip(old.objects, new.objects) where a != b {
                guard let id = a.sourceShapeID, a.decorationSource == nil, a.sourcePreview != true,
                      b.kind == a.kind, a.groupID == b.groupID else { throw unsupported }
                let matches = shapes.filter { $0.element.powerPointObjectID == id }
                guard matches.count == 1, let shape = matches.first?.element else { throw unsupported }
                var expected = a
                if a.frame != b.frame {
                    guard a.groupID == nil, let xf = shape.child("spPr")?.child("xfrm") ?? shape.child("xfrm"),
                          let off = xf.child("off"), let ext = xf.child("ext") else { throw unsupported }
                    for (node, attr, value) in [(off,"x",b.x),(off,"y",b.y),(ext,"cx",b.width),(ext,"cy",b.height)] {
                        guard let attribute = node.unqualifiedAttribute(attr) else { throw unsupported }
                        attribute.stringValue = String(Int((value * 12700).rounded()))
                    }
                    expected.x = b.x; expected.y = b.y; expected.width = b.width; expected.height = b.height
                }
                if expected != b, b.kind == .table, var table = a.table, let target = b.table,
                   let sourceTable = shape.child("graphic")?.child("graphicData")?.child("tbl") {
                    guard target.cells.count == table.cells.count else { throw unsupported }
                    let rows = sourceTable.children(named: "tr")
                    for i in table.cells.indices where table.cells[i] != target.cells[i] {
                        let cell = table.cells[i]
                        guard rows.indices.contains(cell.row) else { throw unsupported }
                        let columns = rows[cell.row].children(named: "tc")
                        guard columns.indices.contains(cell.column), let body = columns[cell.column].child("txBody"),
                              replacePlainText(body, before: cell.text, after: target.cells[i].text) else { throw unsupported }
                        table.cells[i].replaceText(with: target.cells[i].text)
                    }
                    expected.table = table
                }
                if expected != b, b.kind == .text, let body = shape.child("txBody") {
                    var plain = expected
                    plain.replaceText(with: b.text)
                    if plain == b, replacePlainText(body, before: a.text, after: b.text) {
                        expected = b
                    } else {
                        guard b.groupID == nil, body.xmlString.contains("hlink") == false,
                              !body.xmlString.contains(":fld"), !body.xmlString.contains("extLst") else { throw unsupported }
                        let source = PowerPoint.textBox(b, id: 2)
                        let wrapper = "<root xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">\(source)</root>"
                        guard let fresh = try xml(Data(wrapper.utf8)).rootElement()?.child("sp")?.child("txBody")?.copy() as? XMLElement,
                              let parent = body.parent as? XMLElement,
                              doc.rootElement()?.namespace(forPrefix: "a") != nil,
                              doc.rootElement()?.namespace(forPrefix: "p") != nil else { throw unsupported }
                        parent.replaceChild(at: body.index, with: fresh)
                        expected.text = b.text; expected.bold = b.bold; expected.fontSize = b.fontSize
                        expected.textLayout = b.textLayout; expected.characterStyle = b.characterStyle
                        expected.textRuns = b.textRuns; expected.color = b.color
                    }
                }
                guard expected == b else { throw unsupported }
            }
            let saved = doc.xmlData
            guard try xml(saved).rootElement() != nil else { throw unsupported }
            // Verify XML we did not intend to edit inside an otherwise edited page.
            guard let originalBytes = try zip.part(path, maximum: 4 << 20, optional: false) else { throw unsupported }
            let originalDoc = try xml(originalBytes)
            let savedDoc = try xml(saved)
            let protected = "//*[local-name()='timing' or local-name()='transition' or local-name()='graphicFrame' and not(.//*[local-name()='tbl']) or local-name()='AlternateContent' or local-name()='oleObj']"
            let before = try originalDoc.nodes(forXPath: protected).map { $0.xmlString }
            let after = try savedDoc.nodes(forXPath: protected).map { $0.xmlString }
            guard before == after else { throw unsupported }
            edits[path] = saved
            check.objects = new.objects
        }
        check.hiddenInShow = new.hiddenInShow
        // Editor-only navigation metadata has no corresponding slide XML.
        check.bookmarked = new.bookmarked
        check.teachingCue = new.teachingCue
        check.plannedChapterMinutes = new.plannedChapterMinutes
        guard check == new else { throw unsupported }
        return edits
    }

    func write(_ deck: Deck, to destination: URL) throws -> Int {
        try Task.checkCancellation()
        try validateDestination(destination)
        let previousDestination = NativeDocumentStamp(at: destination)
        _ = try deck.validated()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard NativeDocumentStamp(at: url) == stamp, let zip = PowerPointZipIndex(url: url), zip.canPreserve else {
            throw Rebuild(reason: "原件已改变、无法读取或含有不能安全改写的签名或控件。")
        }
        let oldIDs = original.slides.map(\.id)
        let newIDs = deck.slides.map(\.id)
        guard deck.academicMasters == original.academicMasters, deck.pageCanvas == original.pageCanvas, deck.images == original.images,
              oldIDs.count == newIDs.count, Set(oldIDs).count == oldIDs.count,
              Set(oldIDs) == Set(newIDs) else {
            throw Rebuild(reason: "页面集合、页面尺寸或图片资源已改变。")
        }
        var changes = [String: Data]()
        let positions = Dictionary(uniqueKeysWithValues: oldIDs.enumerated().map { ($0.element, $0.offset) })
        var count = 0
        if newIDs != oldIDs {
            // Only reorder slide IDs. Never rename parts or retarget relationships.
            let issue = Rebuild(reason: "无法核对原始页序或分节信息，不能安全调整页序。")
            let path = "ppt/presentation.xml"
            guard let bytes = try zip.part(path, maximum: 4 << 20, optional: false) else { throw issue }
            let doc = try xml(bytes)
            guard let root = doc.rootElement(), !root.xmlString.contains("sectionLst"),
                  !root.xmlString.contains("sldRg"), let list = root.child("sldIdLst"),
                  let relBytes = try zip.part("ppt/_rels/presentation.xml.rels", maximum: 4 << 20, optional: false),
                  let relRoot = try xml(relBytes).rootElement() else { throw issue }
            let nodes = list.children(named: "sldId")
            guard nodes.count == oldIDs.count else { throw issue }
            var targets = [String:String]()
            for rel in relRoot.children(named: "Relationship") {
                guard let key = rel.attribute(forName: "Id")?.stringValue,
                      let target = rel.attribute(forName: "Target")?.stringValue,
                      targets[key] == nil else { throw issue }
                targets[key] = target
            }
            var seen = Set<String>()
            for (i, node) in nodes.enumerated() {
                guard let key = node.attribute(forName: "r:id")?.stringValue,
                      let target = targets[key], let part = original.slides[i].sourcePart as String?,
                      seen.insert(part).inserted, target == "/" + part || "ppt/" + target == part else { throw issue }
            }
            let indices = nodes.map { $0.index }
            let copies = try newIDs.map { id -> XMLElement in
                guard let i = positions[id], let copy = nodes[i].copy() as? XMLElement else { throw issue }
                return copy
            }
            for (index, copy) in Swift.zip(indices, copies) { list.replaceChild(at: index, with: copy) }
            let saved = doc.xmlData
            guard let result = try xml(saved).rootElement()?.child("sldIdLst"),
                  result.children(named: "sldId").map({ $0.attribute(forName: "r:id")?.stringValue }) ==
                    copies.map({ $0.attribute(forName: "r:id")?.stringValue }) else { throw issue }
            changes[path] = saved
            count = Swift.zip(oldIDs, newIDs).filter { $0.0 != $0.1 }.count
        }
        for (index, slide) in deck.slides.enumerated() {
            guard let oldIndex = positions[slide.id] else { throw Rebuild(reason: "原始页面无法定位。") }
            let pair = (original.slides[oldIndex], slide)
            if pair.0 == pair.1 { continue }
            try Task.checkCancellation()
            let parts = try patch(pair.0, pair.1, zip: zip, number: index + 1)
            for (key, data) in parts {
                guard changes[key] == nil else { throw Rebuild(reason: "多个页面共用同一部件。") }
                changes[key] = data
            }
            if !parts.isEmpty && oldIndex == index { count += 1 }
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let candidate = root.appendingPathComponent("copy.pptx")
        try fm.copyItem(at: url, to: candidate)
        guard NativeDocumentStamp(at: url) == stamp else { throw Rebuild(reason: "源文件在导出期间被修改。") }
        if !changes.isEmpty {
            for (key, data) in changes {
                let file = root.appendingPathComponent(key)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file)
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.currentDirectoryURL = root
            process.arguments = ["-q", "-X", candidate.path, "-@"]
            let input = root.appendingPathComponent("files.txt")
            try Data((changes.keys.sorted().joined(separator: "\n") + "\n").utf8).write(to: input)
            let handle = try FileHandle(forReadingFrom: input)
            defer { try? handle.close() }
            process.standardInput = handle
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let checked = PowerPointZipIndex(url: candidate) else { throw Rebuild(reason: "局部写回失败。") }
            guard try checked.preserves(zip, except: Set(changes.keys)) else {
                throw Rebuild(reason: "未编辑的 PPTX 部件发生变化，已停止写入。")
            }
            for (key, data) in changes {
                guard try checked.part(key, maximum: 4 << 20, optional: false) == data else { throw Rebuild(reason: "写回核对失败。") }
            }
        }
        // A long media copy can outlive a concurrent edit or a cancelled export.
        let output = try Data(contentsOf: candidate, options: .mappedIfSafe)
        try Task.checkCancellation()
        try validateDestination(destination)
        guard NativeDocumentStamp(at: url) == stamp,
              NativeDocumentStamp(at: destination) == previousDestination else {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "原件或目标文件在导出期间发生变化，已停止写入。请核对文件后重新导出。"
            ])
        }
        try output.write(to: destination, options: .atomic)
        return count
    }
}

extension SourcePresentation {
    func saveOriginal(_ deck: Deck) throws -> (NativeDocumentStamp, URL, PowerPointAudit) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let conflict = Rebuild(reason: "原文件已变化或包含链接，请重新打开或另存副本。")
        guard url.isFileURL, url.pathExtension.lowercased() == "pptx",
              NativeDocumentStamp(at: url) == stamp,
              try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              (try fm.attributesOfItem(atPath: url.path)[.referenceCount] as? NSNumber)?.intValue == 1 else { throw conflict }
        let old = Dictionary(original.slides.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for slide in deck.slides {
            guard let prior = old[slide.id], prior.bookmarked == slide.bookmarked,
                  prior.teachingCue == slide.teachingCue,
                  prior.plannedChapterMinutes == slide.plannedChapterMinutes else {
                throw Rebuild(reason: "页面集合或专用教学标记发生变化，请另存为 KongSlides 课件。")
            }
        }
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                             appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: dir) }
        let candidate = dir.appendingPathComponent("verified.pptx")
        _ = try write(deck, to: candidate)
        var audit = ClassroomExport.checkPowerPoint(deck, at: candidate)
        guard audit.checkedPages == deck.slides.count, audit.differences.isEmpty else {
            let details = audit.differences.prefix(4).map { "第 \($0.number) 页\($0.detail)" }
            throw Rebuild(reason: "回读核对未通过，已停止写入。" + details.joined(separator: "、"))
        }
        let backup = url.deletingLastPathComponent().appendingPathComponent("KongSlides-备份-\(UUID().uuidString).pptx")
        var coordinationError: NSError?
        var outcome: Result<NativeDocumentStamp, Error>?
        try Task.checkCancellation()
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            outcome = Result {
                guard NativeDocumentStamp(at: target) == stamp else { throw conflict }
                try fm.copyItem(at: target, to: backup)
                try Task.checkCancellation()
                guard NativeDocumentStamp(at: target) == stamp else { throw conflict }
                _ = try fm.replaceItemAt(target, withItemAt: candidate)
                guard let updated = NativeDocumentStamp(at: target) else {
                    throw Rebuild(reason: "替换后未能读取文件信息，请检查原件及备份 " + backup.lastPathComponent)
                }
                return updated
            }
        }
        if let error = coordinationError { throw error }
        guard let result = outcome else { throw conflict }
        audit.summary = "已保存回原 PPTX，原件备份在同一目录：" + backup.lastPathComponent + "。" + audit.summary
        return (try result.get(), backup, audit)
    }
}
