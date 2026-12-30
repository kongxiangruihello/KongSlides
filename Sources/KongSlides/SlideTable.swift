import Foundation

struct SlideTable: Codable, Equatable {
    struct Cell: Codable, Equatable, Identifiable {
        var row: Int
        var column: Int
        var rowSpan = 1
        var columnSpan = 1
        var text = ""
        var fontSize = 18.0
        var bold = false
        var color = Palette.ink
        var fill: String?
        var borders: [String: ImportedBorder]?
        var layout: SlideTextLayout?
        var runs: [SlideTextRun]?

        var id: String { "\(row):\(column)" }

        var textObject: SlideObject {
            SlideObject(text: text, fontSize: fontSize, bold: bold, color: color,
                        textLayout: layout, textRuns: runs)
        }

        mutating func applyTextObject(_ edited: SlideObject) {
            text = edited.text
            fontSize = min(200, max(8, edited.fontSize))
            bold = edited.bold
            color = edited.color
            layout = edited.textLayout
            runs = edited.textRuns
        }

        mutating func replaceText(with value: String) {
            var object = textObject
            object.replaceText(with: value)
            text = object.text
            layout = object.textLayout
            runs = object.textRuns
        }
    }

    var columns: [Double]
    var rows: [Double]
    var cells: [Cell]

    static let maximumCells = 2_500

    var occupancy: [Int]? {
        guard !rows.isEmpty, rows.count <= Self.maximumCells,
              !columns.isEmpty, columns.count <= Self.maximumCells / rows.count,
              (rows + columns).allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 200_000_000 }),
              cells.count <= rows.count * columns.count else { return nil }
        var owners = Array(repeating: -1, count: rows.count * columns.count)
        for (index, cell) in cells.enumerated() {
            guard rows.indices.contains(cell.row), columns.indices.contains(cell.column),
                  (1...(rows.count - cell.row)).contains(cell.rowSpan),
                  (1...(columns.count - cell.column)).contains(cell.columnSpan) else { return nil }
            for row in cell.row..<(cell.row + cell.rowSpan) {
                for column in cell.column..<(cell.column + cell.columnSpan) {
                    let slot = row * columns.count + column
                    guard owners[slot] == -1 else { return nil }
                    owners[slot] = index
                }
            }
        }
        return owners.contains(-1) ? nil : owners
    }

    var isValid: Bool {
        guard cells.allSatisfy({ $0.borders?.values.allSatisfy(\.valid) != false }) else { return false }
        return occupancy != nil && cells.allSatisfy {
            (8...200).contains($0.fontSize) && $0.layout?.isValid != false && $0.textObject.validTextRuns
        }
    }

    static func edges(_ tracks: [Double], across length: Double) -> [Double] {
        let scale = length / tracks.reduce(0, +)
        return tracks.reduce(into: [0.0]) { edges, track in
            edges.append((edges.last ?? 0) + track * scale)
        }
    }

    func cellFrame(for cellID: String, width: Double, height: Double) -> CGRect? {
        guard occupancy != nil, let cell = cells.first(where: { $0.id == cellID }) else { return nil }
        let colEdges = Self.edges(columns, across: width)
        let rowEdges = Self.edges(rows, across: height)
        guard colEdges.indices.contains(cell.column),
              colEdges.indices.contains(cell.column + cell.columnSpan),
              rowEdges.indices.contains(cell.row),
              rowEdges.indices.contains(cell.row + cell.rowSpan) else { return nil }
        return CGRect(
            x: colEdges[cell.column],
            y: rowEdges[cell.row],
            width: max(1, colEdges[cell.column + cell.columnSpan] - colEdges[cell.column]),
            height: max(1, rowEdges[cell.row + cell.rowSpan] - rowEdges[cell.row])
        )
    }

    func cellAt(point: CGPoint, width: Double, height: Double) -> Cell? {
        guard occupancy != nil, width > 0, height > 0 else { return cells.first }
        let colEdges = Self.edges(columns, across: width)
        let rowEdges = Self.edges(rows, across: height)
        for cell in cells {
            let rect = CGRect(
                x: colEdges[cell.column],
                y: rowEdges[cell.row],
                width: colEdges[cell.column + cell.columnSpan] - colEdges[cell.column],
                height: rowEdges[cell.row + cell.rowSpan] - rowEdges[cell.row]
            )
            if rect.contains(point) { return cell }
        }
        return cells.first
    }

    func adjacentCellID(from cellID: String, forward: Bool) -> String? {
        let ordered = cells.sorted { ($0.row, $0.column) < ($1.row, $1.column) }
        guard let current = ordered.firstIndex(where: { $0.id == cellID }) else { return ordered.first?.id }
        let next = current + (forward ? 1 : -1)
        guard ordered.indices.contains(next) else { return nil }
        return ordered[next].id
    }
}

extension SlideTable {
    enum Axis { case row, column }

    mutating func appendTrack(_ axis: Axis) {
        guard occupancy?.count ?? 0 > 0 else { return }
        switch axis {
        case .row:
            guard rows.count < Self.maximumCells / columns.count else { return }
            cells += columns.indices.map { Cell(row: rows.count, column: $0) }
            rows.append(rows.last ?? 1)
        case .column:
            guard columns.count < Self.maximumCells / rows.count else { return }
            cells += rows.indices.map { Cell(row: $0, column: columns.count) }
            columns.append(columns.last ?? 1)
        }
        sortCells()
    }

    mutating func removeTrack(_ axis: Axis, at index: Int) {
        let coordinate: WritableKeyPath<Cell, Int> = axis == .row ? \.row : \.column
        let span: WritableKeyPath<Cell, Int> = axis == .row ? \.rowSpan : \.columnSpan
        let tracks: WritableKeyPath<SlideTable, [Double]> = axis == .row ? \.rows : \.columns
        guard self[keyPath: tracks].indices.contains(index), self[keyPath: tracks].count > 1 else { return }
        self[keyPath: tracks].remove(at: index)
        cells = cells.compactMap { cell in
            var updated = cell
            let start = cell[keyPath: coordinate]
            let length = cell[keyPath: span]
            if start > index { updated[keyPath: coordinate] -= 1 }
            if start <= index && index < start + length {
                guard length > 1 else { return nil }
                updated[keyPath: span] -= 1
            }
            return updated
        }
        sortCells()
    }

    mutating func mergeCell(_ id: String, along axis: Axis) {
        guard let index = cells.firstIndex(where: { $0.id == id }) else { return }
        let cell = cells[index]
        let neighbor = cells.firstIndex {
            switch axis {
            case .row:
                return $0.row == cell.row + cell.rowSpan && $0.column == cell.column && $0.columnSpan == cell.columnSpan
            case .column:
                return $0.column == cell.column + cell.columnSpan && $0.row == cell.row && $0.rowSpan == cell.rowSpan
            }
        }
        guard let neighbor else { return }
        let next = cells[neighbor]
        switch axis {
        case .row: cells[index].rowSpan += next.rowSpan
        case .column: cells[index].columnSpan += next.columnSpan
        }
        if !next.text.isEmpty {
            let combined = [cell.text, next.text].filter { !$0.isEmpty }.joined(separator: "\n")
            cells[index].replaceText(with: combined)
        }
        cells.remove(at: neighbor)
    }

    mutating func splitCell(_ id: String) {
        guard let index = cells.firstIndex(where: { $0.id == id }) else { return }
        let cell = cells[index]
        for row in cell.row..<(cell.row + cell.rowSpan) {
            for column in cell.column..<(cell.column + cell.columnSpan) where row != cell.row || column != cell.column {
                cells.append(Cell(row: row, column: column, fill: cell.fill))
            }
        }
        cells[index].rowSpan = 1
        cells[index].columnSpan = 1
        sortCells()
    }

    mutating func resizeDivider(_ axis: Axis, at dividerIndex: Int, delta: Double, totalLength: Double) {
        guard totalLength > 0, delta.isFinite, occupancy != nil else { return }
        var tracks = axis == .column ? columns : rows
        guard dividerIndex >= 1, dividerIndex < tracks.count else { return }
        let sum = tracks.reduce(0, +)
        guard sum > 0 else { return }
        let scale = totalLength / sum
        let leftLength = tracks[dividerIndex - 1] * scale
        let rightLength = tracks[dividerIndex] * scale
        let pairLength = leftLength + rightLength
        let minLength = min(22.0, pairLength * 0.2)
        guard pairLength > minLength * 2 else { return }
        let updatedLeft = min(pairLength - minLength, max(minLength, leftLength + delta))
        let updatedRight = pairLength - updatedLeft
        tracks[dividerIndex - 1] = min(200_000_000, max(0.001, updatedLeft / scale))
        tracks[dividerIndex] = min(200_000_000, max(0.001, updatedRight / scale))
        if axis == .column {
            columns = tracks
        } else {
            rows = tracks
        }
    }

    mutating func equalizeTracks(_ axis: Axis) {
        guard occupancy != nil else { return }
        if axis == .column {
            columns = Array(repeating: 1.0, count: columns.count)
        } else {
            rows = Array(repeating: 1.0, count: rows.count)
        }
    }

    private func cellCovering(_ idOrCoord: String) -> Cell? {
        if let direct = cells.first(where: { $0.id == idOrCoord }) { return direct }
        let parts = idOrCoord.split(separator: ":")
        guard parts.count == 2, let r = Int(parts[0]), let c = Int(parts[1]) else { return nil }
        return cells.first {
            r >= $0.row && r < ($0.row + $0.rowSpan) &&
            c >= $0.column && c < ($0.column + $0.columnSpan)
        }
    }

    func cellsInRegion(from firstID: String, to secondID: String) -> Set<String> {
        guard let first = cellCovering(firstID),
              let second = cellCovering(secondID) else {
            return Set([firstID, secondID].compactMap { cellCovering($0)?.id })
        }
        var minRow = min(first.row, second.row)
        var maxRow = max(first.row + first.rowSpan, second.row + second.rowSpan)
        var minCol = min(first.column, second.column)
        var maxCol = max(first.column + first.columnSpan, second.column + second.columnSpan)
        for _ in 0..<cells.count {
            var expanded = false
            for cell in cells {
                let cMaxRow = cell.row + cell.rowSpan
                let cMaxCol = cell.column + cell.columnSpan
                let intersects = cell.row < maxRow && cMaxRow > minRow && cell.column < maxCol && cMaxCol > minCol
                if intersects {
                    if cell.row < minRow { minRow = cell.row; expanded = true }
                    if cMaxRow > maxRow { maxRow = cMaxRow; expanded = true }
                    if cell.column < minCol { minCol = cell.column; expanded = true }
                    if cMaxCol > maxCol { maxCol = cMaxCol; expanded = true }
                }
            }
            if !expanded { break }
        }
        return Set(cells.filter {
            $0.row >= minRow && ($0.row + $0.rowSpan) <= maxRow &&
            $0.column >= minCol && ($0.column + $0.columnSpan) <= maxCol
        }.map(\.id))
    }

    func canMergeCells(_ ids: Set<String>) -> Bool {
        guard ids.count >= 2, occupancy != nil else { return false }
        let selected = cells.filter { ids.contains($0.id) }
        guard selected.count == ids.count,
              let minRow = selected.map(\.row).min(),
              let maxRow = selected.map({ $0.row + $0.rowSpan }).max(),
              let minCol = selected.map(\.column).min(),
              let maxCol = selected.map({ $0.column + $0.columnSpan }).max() else { return false }
        let area = (maxRow - minRow) * (maxCol - minCol)
        let covered = selected.reduce(0) { $0 + $1.rowSpan * $1.columnSpan }
        return area > 0 && covered == area
    }

    @discardableResult
    mutating func mergeCells(_ ids: Set<String>) -> String? {
        guard canMergeCells(ids) else { return nil }
        let selected = cells.filter { ids.contains($0.id) }
            .sorted { ($0.row, $0.column) < ($1.row, $1.column) }
        guard var anchor = selected.first,
              let minRow = selected.map(\.row).min(),
              let maxRow = selected.map({ $0.row + $0.rowSpan }).max(),
              let minCol = selected.map(\.column).min(),
              let maxCol = selected.map({ $0.column + $0.columnSpan }).max() else { return nil }
        anchor.row = minRow
        anchor.column = minCol
        anchor.rowSpan = maxRow - minRow
        anchor.columnSpan = maxCol - minCol
        if anchor.fill == nil {
            anchor.fill = selected.compactMap(\.fill).first
        }
        let nonEmptyTexts = selected.map(\.text).filter { !$0.isEmpty }
        let combined = nonEmptyTexts.joined(separator: "\n")
        if combined != anchor.text {
            anchor.replaceText(with: combined)
        }
        cells.removeAll { ids.contains($0.id) }
        cells.append(anchor)
        sortCells()
        return anchor.id
    }

    func canSplitCells(_ ids: Set<String>) -> Bool {
        cells.contains { ids.contains($0.id) && ($0.rowSpan > 1 || $0.columnSpan > 1) }
    }

    mutating func splitCells(_ ids: Set<String>) {
        let targets = cells.filter { ids.contains($0.id) && ($0.rowSpan > 1 || $0.columnSpan > 1) }.map(\.id)
        for id in targets {
            splitCell(id)
        }
    }

    private mutating func sortCells() {
        cells.sort { ($0.row, $0.column) < ($1.row, $1.column) }
    }

    enum TableStylePreset: String, CaseIterable, Identifiable {
        case threeLine
        case zebra
        case grid
        case borderless

        var id: Self { self }

        var title: String {
            switch self {
            case .threeLine: return "学术三线表"
            case .zebra: return "学术斑马纹表"
            case .grid: return "标准网格表"
            case .borderless: return "无框线表"
            }
        }
    }

    enum CellBorderSelectionEdge: String, CaseIterable, Identifiable {
        case all
        case outer
        case top
        case bottom
        case left
        case right
        case none

        var id: Self { self }

        var title: String {
            switch self {
            case .all: return "全框线"
            case .outer: return "外框线"
            case .top: return "上框线"
            case .bottom: return "下框线"
            case .left: return "左框线"
            case .right: return "右框线"
            case .none: return "无框线"
            }
        }
    }

    mutating func applyStylePreset(_ preset: TableStylePreset) {
        let totalRows = rows.count
        let none = ImportedBorder(color: "D2DAE6", width: 0)
        for index in cells.indices {
            let r = cells[index].row
            let endRow = r + cells[index].rowSpan
            switch preset {
            case .threeLine:
                cells[index].fill = nil
                if r == 0 { cells[index].bold = true }
                let topBorder = r == 0 ? ImportedBorder(color: Palette.ink, width: 1.6) : none
                let bottomBorder: ImportedBorder
                if endRow == totalRows {
                    bottomBorder = ImportedBorder(color: Palette.ink, width: 1.6)
                } else if totalRows > 1 && endRow == 1 {
                    bottomBorder = ImportedBorder(color: Palette.ink, width: 0.9)
                } else {
                    bottomBorder = none
                }
                cells[index].borders = [
                    "lnL": none,
                    "lnR": none,
                    "lnT": topBorder,
                    "lnB": bottomBorder
                ]
            case .zebra:
                if r == 0 {
                    cells[index].fill = "E8ECF5"
                    cells[index].bold = true
                } else {
                    cells[index].fill = r.isMultiple(of: 2) ? "F5F7FB" : "FFFFFF"
                }
                let topBorder = r == 0 ? ImportedBorder(color: Palette.ink, width: 1.2) : none
                let bottomBorder: ImportedBorder
                if endRow == totalRows {
                    bottomBorder = ImportedBorder(color: Palette.ink, width: 1.2)
                } else if totalRows > 1 && endRow == 1 {
                    bottomBorder = ImportedBorder(color: Palette.ink, width: 0.9)
                } else {
                    bottomBorder = ImportedBorder(color: "D2DAE6", width: 0.5)
                }
                cells[index].borders = [
                    "lnL": none,
                    "lnR": none,
                    "lnT": topBorder,
                    "lnB": bottomBorder
                ]
            case .grid:
                cells[index].fill = r == 0 ? "EEF2F8" : nil
                if r == 0 { cells[index].bold = true }
                cells[index].borders = nil
            case .borderless:
                cells[index].fill = nil
                cells[index].borders = [
                    "lnL": none,
                    "lnR": none,
                    "lnT": none,
                    "lnB": none
                ]
            }
        }
    }

    mutating func updateCellBorders(_ ids: Set<String>, edge: CellBorderSelectionEdge,
                                    color: String = Palette.ink, width: Double = 1.0) {
        let targets = ids.isEmpty ? Set(cells.map(\.id)) : ids
        let selected = cells.filter { targets.contains($0.id) }
        guard !selected.isEmpty,
              let minRow = selected.map(\.row).min(),
              let maxRow = selected.map({ $0.row + $0.rowSpan }).max(),
              let minCol = selected.map(\.column).min(),
              let maxCol = selected.map({ $0.column + $0.columnSpan }).max() else { return }
        let active = ImportedBorder(color: color, width: max(0.25, min(100, width)))
        let clear = ImportedBorder(color: color, width: 0)
        let fallback = ImportedBorder(color: "D2DAE6", width: 0.6)
        for index in cells.indices where targets.contains(cells[index].id) {
            var map = cells[index].borders ?? [:]
            for key in ["lnL", "lnR", "lnT", "lnB"] where map[key] == nil {
                map[key] = fallback
            }
            let cell = cells[index]
            switch edge {
            case .all:
                map["lnL"] = active
                map["lnR"] = active
                map["lnT"] = active
                map["lnB"] = active
            case .none:
                map["lnL"] = clear
                map["lnR"] = clear
                map["lnT"] = clear
                map["lnB"] = clear
            case .outer:
                map["lnT"] = cell.row == minRow ? active : clear
                map["lnB"] = (cell.row + cell.rowSpan) == maxRow ? active : clear
                map["lnL"] = cell.column == minCol ? active : clear
                map["lnR"] = (cell.column + cell.columnSpan) == maxCol ? active : clear
            case .top:
                if cell.row == minRow { map["lnT"] = active }
            case .bottom:
                if (cell.row + cell.rowSpan) == maxRow { map["lnB"] = active }
            case .left:
                if cell.column == minCol { map["lnL"] = active }
            case .right:
                if (cell.column + cell.columnSpan) == maxCol { map["lnR"] = active }
            }
            cells[index].borders = map
        }
    }
}
