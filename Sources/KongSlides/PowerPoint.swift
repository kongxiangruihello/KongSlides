import Foundation

enum PowerPoint {
    private static let p = "http://schemas.openxmlformats.org/presentationml/2006/main"
    private static let a = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let opc = "http://schemas.openxmlformats.org/package/2006"
    private static let contentPrefix = "application/vnd.openxmlformats-officedocument"
    private static let namespace = "xmlns:p=\"\(p)\" xmlns:a=\"\(a)\" xmlns:r=\"\(r)\""
    private static let xmlHeader = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"

    private struct Part {
        let path: String
        let contentType: String?
        let data: Data

        init(_ path: String, _ xml: String, type: String? = nil) {
            self.path = path
            self.contentType = type
            self.data = Data((PowerPoint.xmlHeader + xml).utf8)
        }

        init(_ path: String, bytes: Data) {
            self.path = path
            self.contentType = nil
            self.data = bytes
        }
    }

    static func write(_ deck: Deck, to destination: URL) throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let package = directory.appendingPathComponent("package")
        try fm.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        for part in try parts(for: deck.validated()) {
            let url = package.appendingPathComponent(part.path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try part.data.write(to: url)
        }
        let replacement = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                     appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: replacement) }
        let archive = replacement.appendingPathComponent("export.pptx")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = package
        zip.arguments = ["-q", "-X", "-D", "-n", ".mp4:.mov:.m4v:.mp3:.m4a", "-r", archive.path, "[Content_Types].xml", "_rels", "ppt"]
        zip.standardOutput = FileHandle.nullDevice
        zip.standardError = FileHandle.nullDevice
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else { throw CocoaError(.fileWriteFileExists) }
            _ = try fm.replaceItemAt(destination, withItemAt: archive)
        } else {
            try fm.moveItem(at: archive, to: destination)
        }
    }

    private static func parts(for deck: Deck) -> [Part] {
        func imageName(_ id: UUID) -> String {
            let jpeg = deck.images[id]?.starts(with: [0xff, 0xd8, 0xff]) == true
            return id.uuidString + (jpeg ? ".jpg" : ".png")
        }
        let hasNotes = deck.slides.contains { !$0.speakerNotes.isEmpty }
        var presentationLinks = [("slideMaster", "slideMasters/slideMaster1.xml")]
        if hasNotes { presentationLinks.append(("notesMaster", "notesMasters/notesMaster1.xml")) }
        let firstSlideRelationship = presentationLinks.count + 1
        let slideIDs = deck.slides.indices.map {
            "<p:sldId id=\"\($0 + 256)\" r:id=\"rId\($0 + firstSlideRelationship)\"/>"
        }.joined()
        presentationLinks += deck.slides.indices.map { ("slide", "slides/slide\($0 + 1).xml") }
        presentationLinks.append(("presProps", "presProps.xml"))
        let notesMasterID = hasNotes ? "<p:notesMasterIdLst><p:notesMasterId r:id=\"rId2\"/></p:notesMasterIdLst>" : ""
        let presenter = """
        <p:presentation \(namespace)>
        <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>
        \(notesMasterID)
        <p:sldIdLst>\(slideIDs)</p:sldIdLst>
        <p:sldSz cx="\(emu(deck.pageCanvas.width))" cy="\(emu(deck.pageCanvas.height))"/>
        <p:notesSz cx="6858000" cy="9144000"/>
        </p:presentation>
        """
        var all: [Part] = [
            Part("_rels/.rels", relations([("officeDocument", "ppt/presentation.xml")])),
            Part("ppt/presentation.xml", presenter, type: "presentation.main"),
            Part("ppt/_rels/presentation.xml.rels", relations(presentationLinks)),
            Part("ppt/presProps.xml", "<p:presentationPr \(namespace)/>", type: "presentationProperties"),
            Part("ppt/slideMasters/slideMaster1.xml", master, type: "slideMaster"),
            Part("ppt/slideMasters/_rels/slideMaster1.xml.rels",
                 relations([("slideLayout", "../slideLayouts/slideLayout1.xml"), ("theme", "../theme/theme1.xml")])),
            Part("ppt/slideLayouts/slideLayout1.xml", layout, type: "slideLayout"),
            Part("ppt/slideLayouts/_rels/slideLayout1.xml.rels",
                 relations([("slideMaster", "../slideMasters/slideMaster1.xml")])),
            Part("ppt/theme/theme1.xml", theme, type: "theme")
        ]
        if hasNotes {
            all.append(Part("ppt/notesMasters/notesMaster1.xml", notesMaster, type: "notesMaster"))
            // PowerPoint expects independent theme parts for the slide and notes masters.
            all.append(Part("ppt/notesMasters/_rels/notesMaster1.xml.rels", relations([("theme", "../theme/theme2.xml")])))
            all.append(Part("ppt/theme/theme2.xml", theme, type: "theme"))
        }
        for (index, sourceSlide) in deck.slides.enumerated() {
            var slide = sourceSlide
            slide.resolveConnectorAttachments()
            let number = index + 1
            var links = [("slideLayout", "../slideLayouts/slideLayout1.xml")]
            if !slide.speakerNotes.isEmpty {
                links.append(("notesSlide", "../notesSlides/notesSlide\(number).xml"))
                all.append(Part("ppt/notesSlides/notesSlide\(number).xml", notes(slide.speakerNotes), type: "notesSlide"))
                all.append(Part("ppt/notesSlides/_rels/notesSlide\(number).xml.rels",
                                relations([("notesMaster", "../notesMasters/notesMaster1.xml"),
                                           ("slide", "../slides/slide\(number).xml")])))
            }
            var groupNumber = slide.objects.count + 2
            let cardinalConnectorShapes: Set<String> = ["rect", "roundRect", "ellipse", "diamond"]
            let shapeIDs = Dictionary(uniqueKeysWithValues: slide.objects.enumerated().compactMap { offset, item -> (UUID, Int)? in
                guard item.kind == .rectangle, cardinalConnectorShapes.contains(item.presetShape ?? "rect") else { return nil }
                return (item.id, offset + 2)
            })
            var fragments = [(path: [String], frame: CGRect, content: String)]()
            for (index, object) in slide.objects.enumerated() {
                var members = ""
                let id = index + 2
                switch object.kind {
                case .text:
                    members += textBox(object, id: id)
                case .rectangle:
                    members += rectangle(object, id: id)
                case .connector:
                    if let line = object.connector { members += connectorXML(line, object: object, id: id, shapeIDs: shapeIDs) }
                case .table:
                    if let table = object.table { members += tableXML(table, object: object, id: id) }
                case .image:
                    if let imageID = object.imageID {
                        links.append(("image", "../media/\(imageName(imageID))"))
                        let poster = links.count
                        if let movie = object.movie {
                            let file = "video-\(number)-\(id).\(movie.format.rawValue)"
                            all.append(Part("ppt/media/" + file, bytes: movie.bytes))
                            links.append((movie.format.audio ? "audio" : "video", "../media/" + file))
                            links.append(("media", "../media/" + file))
                        }
                        members += picture(object, id: id, relationship: poster)
                    }
                }
                var path = [String]()
                if let outer = object.groupID {
                    path = [outer.uuidString] + Array((object.sourceGroups ?? []).dropFirst().prefix(31))
                }
                fragments.append((path, object.frame, members))
            }
            // Coordinates are already in page space. Use identity child transforms
            // at every level so the original group transform is not applied twice.
            func encodeGroup(_ range: Range<Int>, depth: Int) -> String {
                var xml = ""
                var i = range.lowerBound
                while i < range.upperBound {
                    let item = fragments[i]
                    guard item.path.indices.contains(depth) else {
                        xml += item.content
                        i += 1
                        continue
                    }
                    let key = item.path[depth]
                    var bounds = item.frame
                    var j = i + 1
                    while j < range.upperBound, fragments[j].path.indices.contains(depth),
                          fragments[j].path[depth] == key {
                        bounds = bounds.union(fragments[j].frame)
                        j += 1
                    }
                    let x = emu(bounds.minX), y = emu(bounds.minY)
                    let width = emu(bounds.width), height = emu(bounds.height)
                    let groupID = groupNumber
                    groupNumber += 1
                    let children = encodeGroup(i..<j, depth: depth + 1)
                    xml += """
                    <p:grpSp><p:nvGrpSpPr><p:cNvPr id="\(groupID)" name="Group \(groupID)"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
                    <p:grpSpPr><a:xfrm><a:off x="\(x)" y="\(y)"/><a:ext cx="\(width)" cy="\(height)"/>
                    <a:chOff x="\(x)" y="\(y)"/><a:chExt cx="\(width)" cy="\(height)"/></a:xfrm></p:grpSpPr>
                    \(children)</p:grpSp>
                    """
                    i = j
                }
                return xml
            }
            let shapes = encodeGroup(fragments.indices, depth: 0)
            let visibility = slide.isBackup ? " show=\"0\"" : ""
            let slideXML = """
            <p:sld \(namespace)\(visibility)><p:cSld>
            <p:bg><p:bgPr>\(slide.gradient?.xml ?? fill(slide.background))<a:effectLst/></p:bgPr></p:bg>
            \(shapeTree(shapes))
            </p:cSld>\(overrides)\(lectureXML(slide))</p:sld>
            """
            all.append(Part("ppt/slides/slide\(number).xml", slideXML, type: "slide"))
            all.append(Part("ppt/slides/_rels/slide\(number).xml.rels", relations(links)))
        }
        for (id, bytes) in deck.images {
            all.append(Part("ppt/media/\(imageName(id))", bytes: bytes))
        }

        let types = all.compactMap { part -> String? in
            guard let type = part.contentType else { return nil }
            let mime = type == "theme" ? "\(contentPrefix).theme+xml" : "\(contentPrefix).presentationml.\(type)+xml"
            return "<Override PartName=\"/\(part.path)\" ContentType=\"\(mime)\"/>"
        }.joined()
        all.append(Part("[Content_Types].xml", """
        <Types xmlns="\(opc)/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Default Extension="jpg" ContentType="image/jpeg"/>
        <Default Extension="png" ContentType="image/png"/>
        <Default Extension="mp4" ContentType="video/mp4"/>
        <Default Extension="mov" ContentType="video/quicktime"/>
        <Default Extension="mp3" ContentType="audio/mpeg"/>
        <Default Extension="m4a" ContentType="audio/mp4"/>
        <Default Extension="wav" ContentType="audio/wav"/>
        <Default Extension="m4v" ContentType="video/x-m4v"/>
        \(types)</Types>
        """))
        return all
    }

    private static func relations(_ links: [(String, String)]) -> String {
        let entries = links.enumerated().map { i, link in
            let base = link.0 == "media" ? "http://schemas.microsoft.com/office/2007/relationships" : r
            return "<Relationship Id=\"rId\(i + 1)\" Type=\"\(base)/\(link.0)\" Target=\"\(link.1)\"/>"
        }.joined()
        return "<Relationships xmlns=\"\(opc)/relationships\">\(entries)</Relationships>"
    }

    private static func shapeTree(_ shapes: String) -> String {
        """
        <p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
        <p:grpSpPr/>\(shapes)</p:spTree>
        """
    }

    private static func geometry(_ object: SlideObject) -> String {
        var transform = ""
        if let picture = object.pictureAppearance {
            if picture.angle != 0 {
                let angle = (Int((picture.angle * 60_000).rounded()) % 21_600_000 + 21_600_000) % 21_600_000
                transform += " rot=\"\(angle)\""
            }
            if picture.flipHorizontal { transform += " flipH=\"1\"" }
            if picture.flipVertical { transform += " flipV=\"1\"" }
        }
        let effectivePreset = object.presetShape.flatMap { OfficeDrawing.shapes.contains($0) ? $0 : nil }
            ?? ((object.cornerRadius ?? 0) > 0 ? "roundRect" : "rect")
        let avLst: String
        if effectivePreset == "roundRect", let cr = object.cornerRadius {
            let adj = Int((min(0.5, max(0, cr)) * 100_000).rounded())
            avLst = "<a:avLst><a:gd name=\"adj\" fmla=\"val \(adj)\"/></a:avLst>"
        } else {
            avLst = "<a:avLst/>"
        }
        return """
        <a:xfrm\(transform)><a:off x="\(emu(object.x))" y="\(emu(object.y))"/>
        <a:ext cx="\(emu(object.width))" cy="\(emu(object.height))"/></a:xfrm>
        <a:prstGeom prst="\(effectivePreset)">\(avLst)</a:prstGeom>
        """
    }

    private static func textBodyXML(_ object: SlideObject) -> String {
        let margin = object.textLayout?.insets ?? .init()
        let autofit = object.textLayout?.autoFit == .shrink ? "<a:normAutofit/>" : "<a:noAutofit/>"
        return """
        <p:txBody><a:bodyPr numCol="\(object.typeOptions?.columns ?? 1)" spcCol="\(emu(object.typeOptions?.gap ?? 0))" vert="\(object.typeOptions?.vertical == true ? "eaVert" : "horz")" lIns="\(emu(margin.left))" tIns="\(emu(margin.top))" rIns="\(emu(margin.right))" bIns="\(emu(margin.bottom))" wrap="\(object.textLayout?.noWrap == true ? "none" : "square")" anchor="\(object.textLayout?.anchor ?? "t")">\(autofit)</a:bodyPr>
        <a:lstStyle/>\(paragraphs(object.text, fontSize: object.fontSize, bold: object.bold, color: object.color, layout: object.textLayout, object: object))
        </p:txBody>
        """
    }

    static func textBox(_ object: SlideObject, id: Int) -> String {
        """
        <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="Text \(id)"/>
        <p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>
        <p:spPr>\(geometry(object))<a:noFill/><a:ln><a:noFill/></a:ln></p:spPr>
        \(textBodyXML(object))</p:sp>
        """
    }

    static func rectangle(_ object: SlideObject, id: Int) -> String {
        let body = (object.hasShapeText == true && !object.text.isEmpty) ? textBodyXML(object.asTextRenderObject) : ""
        return """
        <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="Rectangle \(id)"/>
        <p:cNvSpPr/><p:nvPr/></p:nvSpPr>
        <p:spPr>\(geometry(object))\(object.hollow == true ? "<a:noFill/>" : fill(object.color))<a:ln w="\(emu(object.outline?.width ?? 0))">\(object.outline?.xml ?? "<a:noFill/>")</a:ln></p:spPr>\(body)</p:sp>
        """
    }

    private static func connectorXML(_ line: SlideConnector, object: SlideObject, id: Int, shapeIDs: [UUID: Int]) -> String {
        let (start, end) = line.endpoints(in: object.frame)
        let startX = emu(start.x), startY = emu(start.y)
        var endX = emu(end.x)
        let endY = emu(end.y)
        // Keep a nonzero extent when a valid, very short line rounds to a point in DrawingML.
        if startX == endX && startY == endY { endX += 1 }
        let flipH = startX > endX ? " flipH=\"1\"" : ""
        let flipV = startY > endY ? " flipV=\"1\"" : ""
        func connection(_ attachment: SlideConnector.Attachment?, tag: String) -> String {
            guard let attachment, let target = shapeIDs[attachment.objectID] else { return "" }
            return "<a:\(tag) id=\"\(target)\" idx=\"\(attachment.edge.rawValue)\"/>"
        }
        let links = connection(line.startAttachment, tag: "stCxn") + connection(line.endAttachment, tag: "endCxn")
        return """
        <p:cxnSp><p:nvCxnSpPr><p:cNvPr id="\(id)" name="Connector \(id)"/><p:cNvCxnSpPr>\(links)</p:cNvCxnSpPr><p:nvPr/></p:nvCxnSpPr>
        <p:spPr><a:xfrm\(flipH)\(flipV)><a:off x="\(min(startX, endX))" y="\(min(startY, endY))"/>
        <a:ext cx="\(abs(endX - startX))" cy="\(abs(endY - startY))"/></a:xfrm>
        <a:prstGeom prst="\(line.routing.powerPointPreset)"><a:avLst/></a:prstGeom>
        <a:ln w="\(emu(line.weight))">\(fill(object.color))<a:prstDash val="\(line.dash.rawValue)"/>
        <a:headEnd type="\(line.startArrow.rawValue)"/><a:tailEnd type="\(line.endArrow.rawValue)"/></a:ln></p:spPr></p:cxnSp>
        """
    }

    private static func tableXML(_ table: SlideTable, object: SlideObject, id: Int) -> String {
        guard let owners = table.occupancy else { return "" }
        let columns = SlideTable.edges(table.columns, across: object.width)
        let rows = SlideTable.edges(table.rows, across: object.height)
        let grid = table.columns.indices.map { column in
            "<a:gridCol w=\"\(max(1, emu(columns[column + 1]) - emu(columns[column])))\"/>"
        }.joined()
        let body = table.rows.indices.map { row in
            let cells = table.columns.indices.map { column in
                let cell = table.cells[owners[row * table.columns.count + column]]
                let horizontal = column != cell.column
                let vertical = row != cell.row
                var attributes = ""
                if !horizontal && cell.columnSpan > 1 { attributes += " gridSpan=\"\(cell.columnSpan)\"" }
                if !vertical && cell.rowSpan > 1 { attributes += " rowSpan=\"\(cell.rowSpan)\"" }
                if horizontal { attributes += " hMerge=\"1\"" }
                if vertical { attributes += " vMerge=\"1\"" }
                if horizontal || vertical {
                    return "<a:tc\(attributes)><a:txBody><a:bodyPr/><a:lstStyle/><a:p/></a:txBody><a:tcPr/></a:tc>"
                }
                let inset = cell.layout?.insets ?? .init()
                let lines = ["lnL", "lnR", "lnT", "lnB"].map { name in
                    let line = cell.borders?[name] ?? ImportedBorder(color: "D2DAE6", width: 0.6)
                    return "<a:\(name) w=\"\(emu(line.width))\">\(line.xml)</a:\(name)>"
                }.joined()
                return """
                <a:tc\(attributes)><a:txBody><a:bodyPr/><a:lstStyle/>
                \(paragraphs(cell.text, fontSize: cell.fontSize, bold: cell.bold, color: cell.color,
                             layout: cell.layout, object: cell.textObject))</a:txBody>
                <a:tcPr anchor="\(cell.layout?.anchor ?? "t")" marL="\(emu(inset.left))" marR="\(emu(inset.right))" marT="\(emu(inset.top))" marB="\(emu(inset.bottom))">
                \(lines)\(cell.fill.map(fill) ?? "<a:noFill/>")</a:tcPr></a:tc>
                """
            }.joined()
            return "<a:tr h=\"\(max(1, emu(rows[row + 1]) - emu(rows[row])))\">\(cells)</a:tr>"
        }.joined()
        return """
        <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="\(id)" name="Table \(id)"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
        <p:xfrm><a:off x="\(emu(object.x))" y="\(emu(object.y))"/>
        <a:ext cx="\(emu(object.width))" cy="\(emu(object.height))"/></p:xfrm>
        <a:graphic><a:graphicData uri="\(a)/table"><a:tbl><a:tblPr/><a:tblGrid>\(grid)</a:tblGrid>\(body)</a:tbl></a:graphicData></a:graphic>
        </p:graphicFrame>
        """
    }

    private static func picture(_ object: SlideObject, id: Int, relationship: Int) -> String {
        let crop: String
        if let area = object.pictureCrop, area.isValid {
            func percent(_ value: Double) -> Int { Int((value * 100_000).rounded()) }
            crop = """
            <a:srcRect l="\(percent(area.left))" t="\(percent(area.top))" r="\(percent(area.right))" b="\(percent(area.bottom))"/>
            """
        } else {
            crop = ""
        }
        let properties = object.movie == nil
            ? "<p:cNvPr id=\"\(id)\" name=\"Image \(id)\"/><p:cNvPicPr/><p:nvPr/>"
            : """
            <p:cNvPr id="\(id)" name="Video \(id)"><a:hlinkClick r:id="" action="ppaction://media"/></p:cNvPr>
            <p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr>
            <p:nvPr><a:\(object.movie?.format.audio == true ? "audioFile" : "videoFile") r:link="rId\(relationship + 1)"/><p:extLst>
            <p:ext uri="{DAA4B4D4-6D71-4841-9C94-3DE7FCFB9230}"><p14:media xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main" r:embed="rId\(relationship + 2)"/></p:ext>
            </p:extLst></p:nvPr>
            """
        let opacity = object.pictureAppearance?.opacity ?? 1
        var effect = opacity < 1 ? "<a:alphaModFix amt=\"\(Int((opacity * 100_000).rounded()))\"/>" : ""
        if let appearance = object.pictureAppearance, appearance.brightness != nil || appearance.contrast != nil {
            effect += "<a:lum bright=\"\(Int(((appearance.brightness ?? 0) * 100000).rounded()))\" contrast=\"\(Int(((appearance.contrast ?? 0) * 100000).rounded()))\"/>"
        }
        return """
        <p:pic><p:nvPicPr>\(properties)</p:nvPicPr>
        <p:blipFill><a:blip r:embed="rId\(relationship)">\(effect)</a:blip>\(crop)<a:stretch><a:fillRect/></a:stretch></p:blipFill>
        <p:spPr>\(geometry(object))</p:spPr></p:pic>
        """
    }

    private static func paragraphs(_ text: String, fontSize: Double, bold: Bool = false,
                                   color: String = Palette.ink, layout: SlideTextLayout? = nil,
                                   object: SlideObject? = nil) -> String {
        let normal = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var rich = object
        if normal != text { rich?.replaceText(with: normal) }
        var offset = 0
        func xmlRun(_ text: String, _ style: SlideTextRun?) -> String {
            let style = style ?? rich?.baseTextStyle
            let size = Int(((style?.size ?? fontSize) * 100).rounded())
            let font = style?.usesSystemFont == true ? nil : style?.fontName ?? layout?.fontName
            let latin = attribute(layout?.westernFont ?? font ?? "Arial")
            let eastAsian = attribute(font ?? "+mn-ea")
            let baseline = Int(((style?.baseline ?? 0) * 100_000).rounded())
            let bold = (style?.bold ?? bold) ? 1 : 0
            let character = style?.characterStyle ?? .init()
            let italic = character.italic ? 1 : 0
            let underline = character.underline ? "sng" : "none"
            let strike = character.strikethrough ? "sngStrike" : "noStrike"
            let spacing = Int((character.spacing * 100).rounded())
            let highlight = character.highlight.map { "<a:highlight><a:srgbClr val=\"\($0)\"/></a:highlight>" } ?? ""
            return """
            <a:r><a:rPr lang="zh-CN" sz="\(size)" b="\(bold)" i="\(italic)" u="\(underline)" strike="\(strike)" spc="\(spacing)" baseline="\(baseline)">
            \(fill(style?.color ?? color))\(highlight)<a:latin typeface="\(latin)"/><a:ea typeface="\(eastAsian)"/>
            </a:rPr><a:t>\(escaped(text))</a:t></a:r>
            """
        }
        return normal.components(separatedBy: "\n").enumerated().map { index, line in
            let format = layout?.paragraphs.indices.contains(index) == true
                ? layout?.paragraphs[index] ?? SlideParagraph() : SlideParagraph()
            let paragraph = paragraphXML(format)
            let start = offset
            offset += line.utf16.count + 1
            if line.isEmpty {
                let size = Int((fontSize * 100).rounded())
                return "<a:p>\(paragraph)<a:endParaRPr lang=\"zh-CN\" sz=\"\(size)\"/></a:p>"
            }
            let parts = rich?.textSegments(in: start..<(offset - 1)) ?? [(line, nil)]
            let runs = parts.map { content, style in
                content.components(separatedBy: "\u{2028}").map { $0.isEmpty ? "" : xmlRun($0, style) }
                    .joined(separator: "<a:br/>")
            }.joined()
            return "<a:p>\(paragraph)\(runs)</a:p>"
        }.joined()
    }

    private static func paragraphXML(_ format: SlideParagraph) -> String {
        if format == SlideParagraph() { return "<a:pPr marL=\"0\" indent=\"0\"/>" }
        let alignment: String
        switch format.alignment {
        case .left: alignment = "l"
        case .center: alignment = "ctr"
        case .right: alignment = "r"
        case .justified: alignment = "just"
        case .distributed: alignment = "dist"
        }
        var children = ""
        if let multiple = format.lineMultiple {
            children += "<a:lnSpc><a:spcPct val=\"\(Int((multiple * 100_000).rounded()))\"/></a:lnSpc>"
        } else if let height = format.lineHeight {
            children += "<a:lnSpc><a:spcPts val=\"\(Int((height * 100).rounded()))\"/></a:lnSpc>"
        }
        if format.before > 0 { children += "<a:spcBef><a:spcPts val=\"\(Int((format.before * 100).rounded()))\"/></a:spcBef>" }
        if format.after > 0 { children += "<a:spcAft><a:spcPts val=\"\(Int((format.after * 100).rounded()))\"/></a:spcAft>" }
        switch format.bullet {
        case .symbol(let sign):
            children += "<a:buChar char=\"\(attribute(sign))\"/>"
        case .numbered(let number, let rule):
            let supported = SlideParagraph.numbering
            let kind = supported.contains(rule) ? rule : "arabicPeriod"
            children += "<a:buAutoNum type=\"\(kind)\" startAt=\"\(min(32_767, max(1, number)))\"/>"
        case nil:
            children += "<a:buNone/>"
        }
        var extra = ""
        if let level = format.level { extra += " lvl=\"\(level)\"" }
        if let right = format.right { extra += " marR=\"\(emu(right))\"" }
        if let cjk = format.eastAsianBreak { extra += " eaLnBrk=\"\(cjk ? 1 : 0)\"" }
        if let wrap = format.breakWords { extra += " latinLnBrk=\"\(wrap ? 1 : 0)\"" }
        if let interval = format.tabInterval { extra += " defTabSz=\"\(emu(interval))\"" }
        return "<a:pPr\(extra) marL=\"\(emu(format.left))\" indent=\"\(emu(format.firstLine))\" algn=\"\(alignment)\">\(children)</a:pPr>"
    }

    private static func attribute(_ text: String) -> String {
        escaped(text).replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func escaped(_ text: String) -> String {
        let clean = String(text.unicodeScalars.filter {
            $0.value == 9 || (0x20...0xD7FF).contains($0.value) ||
                (0xE000...0xFFFD).contains($0.value) || (0x10000...0x10FFFF).contains($0.value)
        })
        return clean.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func fill(_ hex: String) -> String {
        let rgb = hex.count == 6 && Int(hex, radix: 16) != nil ? hex : Palette.ink
        return "<a:solidFill><a:srgbClr val=\"\(rgb)\"/></a:solidFill>"
    }

    private static func emu(_ points: Double) -> Int { Int((points * 12_700).rounded()) }

    private static func lectureXML(_ slide:Slide) -> String {
        var result = ""
        switch slide.cut ?? .instant {
        case .instant: break
        case .dissolve: result = "<p:transition><p:fade/></p:transition>"
        case .push: result = "<p:transition><p:push dir=\"l\"/></p:transition>"
        case .wipe: result = "<p:transition><p:wipe dir=\"r\"/></p:transition>"
        }
        var children = ""
        var id = 3
        let ids = Dictionary(uniqueKeysWithValues:slide.objects.enumerated().map { ($0.element.id,$0.offset+2) })
        for cue in LecturePlan(slide).cues {
            let effect = cue.effect
            guard effect.trigger == .click, effect.kind == .appear || effect.kind == .vanish,
                  let target = ids[cue.id] else { continue }
            let preset = effect.kind.exit ? "exit" : "entr"
            let value = effect.kind.exit ? "hidden" : "visible"
            children += """
            <p:par><p:cTn id="\(id)" fill="hold"><p:stCondLst><p:cond delay="indefinite"/></p:stCondLst><p:childTnLst>
            <p:par><p:cTn id="\(id+1)" fill="hold"><p:stCondLst><p:cond delay="0"/></p:stCondLst><p:childTnLst>
            <p:par><p:cTn id="\(id+2)" presetID="1" presetClass="\(preset)" presetSubtype="0" fill="hold" nodeType="clickEffect"><p:stCondLst><p:cond delay="\(Int(effect.delay*1000))"/></p:stCondLst><p:childTnLst>
            <p:set><p:cBhvr><p:cTn id="\(id+3)" dur="1" fill="hold"/><p:tgtEl><p:spTgt spid="\(target)"/></p:tgtEl><p:attrNameLst><p:attrName>style.visibility</p:attrName></p:attrNameLst></p:cBhvr><p:to><p:strVal val="\(value)"/></p:to></p:set>
            </p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par>
            """
            id += 4
        }
        guard !children.isEmpty else { return result }
        return result + """
        <p:timing><p:tnLst><p:par><p:cTn id="1" dur="indefinite" restart="never" nodeType="tmRoot"><p:childTnLst>
        <p:seq concurrent="1" nextAc="seek"><p:cTn id="2" dur="indefinite" nodeType="mainSeq"><p:childTnLst>\(children)</p:childTnLst></p:cTn>
        <p:prevCondLst><p:cond evt="onPrev" delay="0"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:prevCondLst>
        <p:nextCondLst><p:cond evt="onNext" delay="0"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:nextCondLst>
        </p:seq></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>
        """
    }

    private static let overrides = "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>"
    private static let mapping = """
    <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2"
    accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
    """

    private static var master: String {
        """
        <p:sldMaster \(namespace)><p:cSld>\(shapeTree(""))</p:cSld>\(mapping)
        <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>
        <p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>
        """
    }

    private static var layout: String {
        """
        <p:sldLayout \(namespace) type="blank" preserve="1">
        <p:cSld name="Blank">\(shapeTree(""))</p:cSld>\(overrides)</p:sldLayout>
        """
    }

    private static func notes(_ text: String) -> String {
        "<p:notes \(namespace)><p:cSld>\(shapeTree(notesPlaceholder(text)))</p:cSld>\(overrides)</p:notes>"
    }

    private static var notesMaster: String {
        """
        <p:notesMaster \(namespace)><p:cSld>\(shapeTree(notesPlaceholder("", master: true)))</p:cSld>
        \(mapping)<p:notesStyle/></p:notesMaster>
        """
    }

    private static func notesPlaceholder(_ text: String, master: Bool = false) -> String {
        let rect = SlideObject(x: 45, y: 365, width: 450, height: 290)
        return """
        <p:sp><p:nvSpPr><p:cNvPr id="2" name="Notes"/><p:cNvSpPr/><p:nvPr>
        <p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr>
        <p:spPr>\(master ? geometry(rect) : "")</p:spPr>
        <p:txBody><a:bodyPr/><a:lstStyle/>\(paragraphs(text, fontSize: 12))</p:txBody>
        </p:sp>
        """
    }

    private static var theme: String {
        let colors = [("dk1", "23253A"), ("lt1", "FFFFFF"), ("dk2", "343751"), ("lt2", "F8F5EE"),
                      ("accent1", "5045A8"), ("accent2", "A34E42"), ("accent3", "286B61"),
                      ("accent4", "825C27"), ("accent5", "4C739A"), ("accent6", "77618C"),
                      ("hlink", "245E9A"), ("folHlink", "674F88")]
        let scheme = colors.map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }.joined()
        let fonts = "<a:latin typeface=\"Arial\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/><a:font script=\"Hans\" typeface=\"Microsoft YaHei\"/>"
        let fillStyle = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"
        let effects = String(repeating: "<a:effectStyle><a:effectLst/></a:effectStyle>", count: 3)
        let lines = [9525, 19050, 28575].map { "<a:ln w=\"\($0)\">\(fillStyle)</a:ln>" }.joined()
        let fills = String(repeating: fillStyle, count: 3)
        return """
        <a:theme xmlns:a="\(a)" name="KongSlides"><a:themeElements><a:clrScheme name="KongSlides">\(scheme)</a:clrScheme>
        <a:fontScheme name="KongSlides"><a:majorFont>\(fonts)</a:majorFont><a:minorFont>\(fonts)</a:minorFont></a:fontScheme>
        <a:fmtScheme name="KongSlides"><a:fillStyleLst>\(fills)</a:fillStyleLst><a:lnStyleLst>\(lines)</a:lnStyleLst>
        <a:effectStyleLst>\(effects)</a:effectStyleLst><a:bgFillStyleLst>\(fills)</a:bgFillStyleLst></a:fmtScheme>
        </a:themeElements></a:theme>
        """
    }
}
