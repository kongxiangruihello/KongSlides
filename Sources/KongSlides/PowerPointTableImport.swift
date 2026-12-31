import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct ImportedTable {
    let object: SlideObject
    var warnings: [String] = []

    init?(_ element: XMLElement, transform: XMLElement?, context: PowerPointLayout, unit: Double, coordinates: PowerPointGroup) {
        let columnNodes = element.child("tblGrid")?.children(named: "gridCol") ?? []
        let rowNodes = element.children(named: "tr")
        guard !rowNodes.isEmpty, !columnNodes.isEmpty,
              columnNodes.count <= SlideTable.maximumCells / rowNodes.count else { return nil }
        let columns = columnNodes.map { $0.number("w") ?? 0 }
        let rows = rowNodes.map { $0.number("h") ?? 0 }
        guard (rows + columns).allSatisfy({ $0 > 0 && $0 <= 200_000_000 }) else { return nil }
        let origin = transform?.child("off")
        let extent = transform?.child("ext")
        let width = extent?.number("cx") ?? columns.reduce(0, +)
        let height = extent?.number("cy") ?? rows.reduce(0, +)
        guard let frame = coordinates.frame(x: origin?.number("x") ?? 0, y: origin?.number("y") ?? 0,
                                            width: width, height: height, unit: unit) else { return nil }
        let textUnit = unit * coordinates.textScale
        let columnEdges = SlideTable.edges(columns, across: frame.width)
        let rowEdges = SlideTable.edges(rows, across: frame.height)
        var cells: [SlideTable.Cell] = []
        var approximate = element.child("tblPr")?.child("tableStyleId") != nil ||
            element.child("tblPr")?.child("tableStyle") != nil

        for (row, rowNode) in rowNodes.enumerated() {
            let nodes = rowNode.children(named: "tc")
            guard nodes.count == columns.count else { return nil }
            for (column, node) in nodes.enumerated() {
                if ["1", "true"].contains(node.value("hMerge") ?? "") ||
                    ["1", "true"].contains(node.value("vMerge") ?? "") { continue }
                let rowSpan = Int(node.value("rowSpan") ?? "1") ?? 0
                let columnSpan = Int(node.value("gridSpan") ?? "1") ?? 0
                guard (1...(rows.count - row)).contains(rowSpan),
                      (1...(columns.count - column)).contains(columnSpan) else { return nil }
                let cellWidth = columnEdges[column + columnSpan] - columnEdges[column]
                let cellHeight = rowEdges[row + rowSpan] - rowEdges[row]
                let properties = node.child("tcPr")
                var cell = SlideTable.Cell(row: row, column: column, rowSpan: rowSpan, columnSpan: columnSpan)
                cell.fill = properties.flatMap { context.color($0) }
                var borders = [String: ImportedBorder]()
                for name in ["lnL","lnR","lnT","lnB"] {
                    guard let line = properties?.child(name) else { continue }
                    let width = line.child("noFill") == nil ? min(100, max(0, (line.number("w") ?? 7620) * textUnit)) : 0
                    let color = context.color(line) ?? "D2DAE6"
                    let dash = line.child("prstDash")?.value("val")
                        .flatMap(SlideConnector.Dash.init(rawValue:))
                        .flatMap { $0 == .solid ? nil : $0 }
                    if color != "D2DAE6" || abs(width - 0.6) > 0.00001 || dash != nil {
                        borders[name] = ImportedBorder(color: color, width: width, dash: dash)
                    }
                }
                if !borders.isEmpty { cell.borders = borders }
                let lineNames = ["lnL", "lnR", "lnT", "lnB", "lnTlToBr", "lnBlToTr"]
                approximate = approximate || lineNames.contains { name in
                    guard let line = properties?.child(name) else { return false }
                    let unsupportedDash = line.child("prstDash")?.value("val").map { SlideConnector.Dash(rawValue: $0) == nil } ?? false
                    return unsupportedDash || !["lnL", "lnR", "lnT", "lnB"].contains(name)
                } || ["gradFill", "blipFill", "pattFill", "cell3D"].contains { properties?.child($0) != nil } ||
                    properties?.child("solidFill").map { fill in
                        cell.fill == nil || fill.elementChildren.first?.elementChildren.isEmpty == false
                    } == true ||
                    (properties?.value("anchor").map { !["t", "ctr", "b"].contains($0) } ?? false) ||
                    (properties?.value("vert").map { $0 != "horz" } ?? false)
                if let body = node.child("txBody") {
                    cell.text = body.text(softBreak: "\u{2028}")
                    let imported = ImportedText(body: body, shape: node, ancestry: [node], context: context,
                                                unit: textUnit, frame: CGRect(x: 0, y: 0, width: cellWidth, height: cellHeight))
                    cell.fontSize = imported.size ?? min(200, max(8, 18 * coordinates.textScale))
                    cell.bold = imported.bold
                    cell.color = imported.color
                    var layout = imported.layout
                    if let anchor = properties?.value("anchor"), ["ctr","b"].contains(anchor) { layout.anchor = anchor }
                    func margin(_ name: String, defaultValue: Double, dimension: Double) -> Double {
                        min(dimension / 2, max(0, (properties?.number(name) ?? defaultValue) * textUnit))
                    }
                    layout.insets = .init(left: margin("marL", defaultValue: 91_440, dimension: cellWidth),
                                         top: margin("marT", defaultValue: 45_720, dimension: cellHeight),
                                         right: margin("marR", defaultValue: 91_440, dimension: cellWidth),
                                         bottom: margin("marB", defaultValue: 45_720, dimension: cellHeight))
                    cell.layout = layout
                    if let first = imported.runs.first,
                       first.baseline != 0 || first.characterStyle != nil || imported.runs.contains(where: { !$0.matchesStyle(first) }) {
                        cell.runs = imported.runs
                    }
                    approximate = approximate || imported.mixed || imported.approximateParagraph
                }
                cells.append(cell)
            }
        }
        let table = SlideTable(columns: columns, rows: rows, cells: cells)
        guard table.isValid else { return nil }
        object = SlideObject(kind: .table, x: frame.minX, y: frame.minY, width: frame.width, height: frame.height, table: table)
        if transform?.hasPowerPointReorientation == true { warnings.append("的旋转或翻转未保留。") }
        if approximate { warnings.append("的主题样式、特殊边框或局部排版已简化。") }
    }
}
