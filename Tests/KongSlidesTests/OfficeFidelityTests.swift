import AppKit
import XCTest
@testable import KongSlides

final class OfficeFidelityTests: XCTestCase {
    private func workingDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func replace(_ parts: [String: Data], in url: URL) throws {
        let root = url.deletingLastPathComponent()
        for (path, data) in parts {
            let target = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = root
        zip.arguments = ["-q", "-X", url.path] + parts.keys.sorted()
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
    }

    func testRepeatedMasterDecorationsKeepDistinctIdentities() throws {
        let root = try workingDirectory()
        let url = root.appendingPathComponent("重复母版.pptx")
        let pages = (1...100).map { Slide.titleSlide("课件 \($0)", subtitle: "课堂") }
        try PowerPoint.write(Deck(slides: pages), to: url)
        let path = "ppt/slideMasters/slideMaster1.xml"
        let zip = try XCTUnwrap(PowerPointZipIndex(url: url))
        let original = String(decoding: try XCTUnwrap(zip.part(path, maximum: 1 << 20, optional: false)), as: UTF8.self)
        let banner = """
        <p:sp><p:nvSpPr><p:cNvPr id="42" name="页眉"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
        <p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="8000000" cy="120000"/></a:xfrm>
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val="004488"/></a:solidFill></p:spPr></p:sp>
        """
        let xml = original.replacingOccurrences(of: "</p:spTree>", with: banner + "</p:spTree>")
        try replace([path: Data(xml.utf8)], in: url)
        let deck = try PowerPoint.read(url, prepareImage: { $0 }).deck
        let bars = deck.slides.compactMap { $0.objects.first { $0.decorationSource == .master && $0.sourceShapeID == "42" } }
        XCTAssertEqual(Set(bars.map(\.id)).count, 100)
        XCTAssertTrue(bars.allSatisfy { $0.color == "004488" })
    }

    func testChartDiagramAndTimingSurviveTitleEdit() throws {
        let root = try workingDirectory()
        let url = root.appendingPathComponent("课件.pptx")
        let copy = root.appendingPathComponent("另存.pptx")
        try PowerPoint.write(Deck(slides: [.titleSlide("学而", subtitle: "第一章")]), to: url)
        let zip = try XCTUnwrap(PowerPointZipIndex(url: url))
        func text(_ path: String) throws -> String {
            String(decoding: try XCTUnwrap(zip.part(path, maximum: 1 << 20, optional: false)), as: UTF8.self)
        }
        let slide = "ppt/slides/slide1.xml", rels = "ppt/slides/_rels/slide1.xml.rels"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        func frame(_ id: Int, _ type: String, _ body: String) -> String {
            """
            <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="\(id)" name="\(type)"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
            <p:xfrm><a:off x="0" y="2500000"/><a:ext cx="2500000" cy="1100000"/></p:xfrm>
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/\(type)">\(body)</a:graphicData></a:graphic></p:graphicFrame>
            """
        }
        let frames = frame(41, "chart", "<c:chart xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/chart\" r:id=\"rId40\"/>") +
            frame(42, "diagram", "<d:relIds xmlns:d=\"http://schemas.openxmlformats.org/drawingml/2006/diagram\" r:dm=\"rId41\"/>")
        let transition = "<p:transition spd=\"slow\"><p:fade/></p:transition><p:timing><p:tnLst><p:par><p:cTn id=\"1\" dur=\"indefinite\" nodeType=\"tmRoot\"/></p:par></p:tnLst></p:timing>"
        let page = try text(slide).replacingOccurrences(of: "</p:spTree>", with: frames + "</p:spTree>")
            .replacingOccurrences(of: "</p:sld>", with: transition + "</p:sld>")
        let relations = try text(rels).replacingOccurrences(of: "</Relationships>", with: """
            <Relationship Id="rId40" Type="\(office)/chart" Target="../charts/chart1.xml"/>
            <Relationship Id="rId41" Type="\(office)/diagramData" Target="../diagrams/data1.xml"/></Relationships>
            """)
        let chart = "ppt/charts/chart1.xml", diagram = "ppt/diagrams/data1.xml"
        let parts = [slide: Data(page.utf8), rels: Data(relations.utf8),
                     chart: Data("<chartSpace><chart><v>42</v></chart></chartSpace>".utf8),
                     diagram: Data("<dataModel><t>礼乐</t></dataModel>".utf8)]
        try replace(parts, in: url)
        let deck = try PowerPoint.read(url, prepareImage: { $0 }).deck
        let previews = deck.slides[0].objects.filter { $0.sourcePreview == true }
        XCTAssertEqual(previews.count, 2)
        XCTAssertTrue(previews.contains { $0.text.contains("礼乐") })
        XCTAssertTrue(previews.contains { $0.text.contains("42") })
        var edited = deck
        edited.slides[0].objects[0].replaceText(with: "学而第一")
        let package = SourcePresentation(url: url, stamp: try XCTUnwrap(NativeDocumentStamp(at: url)), original: deck)
        XCTAssertEqual(try package.write(edited, to: copy), 1)
        let output = try XCTUnwrap(PowerPointZipIndex(url: copy))
        for part in [rels, chart, diagram] {
            XCTAssertEqual(try output.part(part, maximum: 1 << 20, optional: false), parts[part])
        }
        let doc = try XMLDocument(data: XCTUnwrap(output.part(slide, maximum: 1 << 20, optional: false)))
        XCTAssertNotNil(doc.rootElement()?.child("timing")?.child("tnLst"))
        XCTAssertNotNil(doc.rootElement()?.child("transition")?.child("fade"))
        XCTAssertEqual(try PowerPoint.read(copy, prepareImage: { $0 }).deck.slides[0].title, "学而第一")
    }

    func testBackgroundImageAlternateContentAndSlideNumber() throws {
        let url = try workingDirectory().appendingPathComponent("背景.pptx")
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGOUt0piYGBgYmBgYGBgAAAIqwC/4jgdqwAAAABJRU5ErkJggg=="))
        let id = UUID()
        let slide = Slide(objects: [SlideObject(kind: .image, imageID: id)])
        try PowerPoint.write(Deck(slides: [slide], images: [id: bytes]), to: url)
        let archive = try XCTUnwrap(PowerPointZipIndex(url: url))
        let path = "ppt/slides/slide1.xml"
        var xml = String(decoding: try XCTUnwrap(archive.part(path, maximum: 1 << 20, optional: false)), as: UTF8.self)
        let begin = try XCTUnwrap(xml.range(of: "<p:bg>"))
        let end = try XCTUnwrap(xml.range(of: "</p:bg>"))
        xml.replaceSubrange(begin.lowerBound..<end.upperBound, with: """
            <p:bg><p:bgPr><a:blipFill><a:blip r:embed="rId2"/><a:stretch><a:fillRect/></a:stretch></a:blipFill></p:bgPr></p:bg>
            """)
        let footer = """
        <p:sp><p:nvSpPr><p:cNvPr id="30" name="页码"/><p:cNvSpPr/><p:nvPr><p:ph type="sldNum"/></p:nvPr></p:nvSpPr>
        <p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="1270000" cy="400000"/></a:xfrm></p:spPr>
        <p:txBody><a:bodyPr/><a:p><a:fld type="slidenum"><a:t>999</a:t></a:fld></a:p></p:txBody></p:sp>
        """
        xml = xml.replacingOccurrences(of: "<p:pic>", with: "<mc:AlternateContent xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\"><mc:Choice Requires=\"p\"/><mc:Fallback><p:pic>")
            .replacingOccurrences(of: "</p:pic>", with: "</p:pic></mc:Fallback></mc:AlternateContent>" + footer)
        try replace([path: Data(xml.utf8)], in: url)
        let deck = try PowerPoint.read(url, prepareImage: { $0 }).deck
        let objects = deck.slides[0].objects
        XCTAssertEqual(objects.first?.objectName, "页面背景")
        XCTAssertEqual(objects.filter { $0.kind == .image }.count, 2)
        XCTAssertEqual(deck.images.count, 1)
        XCTAssertEqual(objects.last?.text, "1")
        XCTAssertEqual(objects.first?.width, deck.pageCanvas.width)
    }

    func testNewShapeAndNotesRetainPackageAndDetectReplacement() throws {
        let folder = try workingDirectory()
        let file = folder.appendingPathComponent("原件.pptx")
        let target = folder.appendingPathComponent("副本.pptx")
        var slide = Slide.titleSlide("礼乐", subtitle: "经学")
        slide.speakerNotes = "旧讲稿"
        try PowerPoint.write(Deck(slides: [slide]), to: file)
        let baseline = try PowerPoint.read(file, prepareImage: { $0 }).deck
        let source = SourcePresentation(url: file, stamp: try XCTUnwrap(NativeDocumentStamp(at: file)), original: baseline)
        var changed = baseline
        changed.slides[0].speakerNotes = "新讲稿"
        changed.slides[0].objects.append(SlideObject(text: "追加引文"))
        XCTAssertEqual(try source.write(changed, to: target), 1)
        let copy = try PowerPoint.read(target, prepareImage: { $0 }).deck
        XCTAssertEqual(copy.slides[0].objects.last?.text, "追加引文")
        XCTAssertEqual(copy.slides[0].speakerNotes, "新讲稿")
        let previous = try Data(contentsOf: target)
        try Data("内容已经改变".utf8).write(to: file, options: .atomic)
        XCTAssertThrowsError(try source.write(changed, to: target))
        XCTAssertEqual(previous, try Data(contentsOf: target))
    }

    func testMixedFontsSpacingAndAutomaticFit() throws {
        let shape = try XMLElement(xmlString: """
        <sp><txBody><bodyPr anchor="ctr"><normAutofit fontScale="80000"/></bodyPr><p>
        <pPr lvl="2" marL="127000" marR="254000" indent="-63500"><lnSpc><spcPts val="2400"/></lnSpc>
        <spcBef><spcPts val="600"/></spcBef><spcAft><spcPts val="800"/></spcAft><buAutoNum type="romanUcPeriod" startAt="4"/></pPr>
        <r><rPr b="1" i="1" sz="3000" baseline="30000" spc="150"><latin typeface="Helvetica"/><ea typeface="Songti SC"/></rPr><t>𠮷學ABC</t></r>
        </p></txBody></sp>
        """)
        let parsed = ImportedText(body: try XCTUnwrap(shape.child("txBody")), shape: shape, ancestry: [shape],
                                  context: PowerPointLayout(), unit: 1.0 / 12700, frame: CGRect(x: 0,y: 0,width: 500,height: 100))
        XCTAssertEqual(parsed.runs.map(\.fontName), ["Songti SC","Helvetica"])
        XCTAssertEqual(parsed.runs.map(\.length), [3,3])
        XCTAssertEqual(parsed.runs.last?.baseline, 0.3)
        XCTAssertEqual(parsed.runs.first?.characterStyle?.italic, true)
        XCTAssertEqual(try XCTUnwrap(parsed.runs.first?.characterStyle?.spacing), 1.5, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(parsed.size), 24, accuracy: 0.01)
        XCTAssertEqual(parsed.layout.anchor, "ctr")
        let p = try XCTUnwrap(parsed.layout.paragraphs.first)
        XCTAssertEqual(p.bullet?.marker, "IV.")
        XCTAssertEqual(p.level, 2)
        XCTAssertEqual(p.left, 10, accuracy: 0.01)
        XCTAssertEqual(p.firstLine, -5, accuracy: 0.01)
        XCTAssertEqual(p.before, 6, accuracy: 0.01)
        XCTAssertEqual(p.after, 8, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(p.right), 20, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(p.lineHeight), 24, accuracy: 0.01)
    }

    func testGradientShapeImageAndTableRoundTrip() throws {
        let url = try workingDirectory().appendingPathComponent("图文.pptx")
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGOUt0piYGBgYmBgYGBgAAAIqwC/4jgdqwAAAABJRU5ErkJggg=="))
        let id = UUID()
        var page = Slide()
        let ink = ImportedBorder(color: "336699", width: 2)
        var shape = SlideObject(kind: .rectangle, x: 120, y: 20, width: 120, height: 80, color: "223344")
        shape.presetShape = "rightArrow"
        shape.outline = ink
        shape.pictureAppearance = .init(angle: 30, flipVertical: true)
        var cell = SlideTable.Cell(row: 0, column: 0, text: "天命", fill: "EEFFAA")
        cell.borders = ["lnL": ink]
        let table = SlideTable(columns: [1], rows: [1], cells: [cell])
        page.objects = [shape, SlideObject(kind: .image, imageID: id, pictureCrop: .init(left: -0.05, right: 0.1),
                         pictureAppearance: .init(opacity: 0.7, brightness: 0.2, contrast: -0.15)),
                        SlideObject(kind: .table, y: 250, table: table)]
        for fill in ["<lin ang=\"2700000\"/>","<path path=\"circle\"/>"] {
            let gradient = try XMLElement(xmlString: "<gradFill><gsLst><gs pos=\"0\"><srgbClr val=\"EDF2FC\"/></gs><gs pos=\"100000\"><srgbClr val=\"FFFFFF\"/></gs></gsLst>\(fill)</gradFill>")
            page.gradient = try XCTUnwrap(SlideGradient(gradient, context: PowerPointLayout()))
            let deck = Deck(slides: [page], images: [id: image])
            try PowerPoint.write(deck, to: url)
            let actual = try PowerPoint.read(url, prepareImage: { $0 }).deck
            let result = try XCTUnwrap(actual.slides.first)
            XCTAssertEqual(result.gradient, page.gradient)
            XCTAssertEqual(result.objects.first?.presetShape, shape.presetShape)
            XCTAssertEqual(result.objects.first?.pictureAppearance, shape.pictureAppearance)
            XCTAssertEqual(result.objects.last?.table?.cells.first?.borders?["lnL"]?.color, ink.color)
            let picture = try XCTUnwrap(result.objects.first { $0.kind == .image })
            XCTAssertEqual(picture.pictureCrop, page.objects[1].pictureCrop)
            XCTAssertEqual(picture.pictureAppearance, page.objects[1].pictureAppearance)
            XCTAssertNotNil(ClassroomExport.image(result, images: actual.images, canvas: actual.pageCanvas, longEdge: 360))
        }
    }
}
