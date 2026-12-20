import Foundation

public struct TableGridData: Equatable, Sendable {
    public var header: [TableCell?]?
    public var rows: [[TableCell?]]
    public var columnCount: Int

    public init(header: [TableCell?]?, rows: [[TableCell?]], columnCount: Int) {
        self.header = header
        self.rows = rows
        self.columnCount = columnCount
    }
}

public extension TableBlock {
    /// Expands cells into a rectangular grid, respecting colSpan/rowSpan.
    /// `nil` marks positions covered by a merged cell (the text lives at the origin cell).
    var grid: TableGridData {
        let sourceRows: [TableRow] = (header.map { [$0] } ?? []) + rows
        let columns = max(1, columnCount, sourceRows.map { row in row.cells.reduce(0) { $0 + max(1, $1.colSpan ?? 1) } }.max() ?? 1)
        let rowCount = sourceRows.count
        var grid = Array(repeating: Array<TableCell?>(repeating: nil, count: columns), count: rowCount)
        var occupied = Array(repeating: Array<Bool>(repeating: false, count: columns), count: rowCount)
        for r in 0..<rowCount {
            var c = 0
            for cell in sourceRows[r].cells {
                while c < columns && occupied[r][c] { c += 1 }
                if c >= columns { break }
                let colSpan = max(1, cell.colSpan ?? 1)
                let rowSpan = max(1, cell.rowSpan ?? 1)
                grid[r][c] = cell
                let lastRow = min(rowCount, r + rowSpan)
                let lastCol = min(columns, c + colSpan)
                for rr in r..<lastRow {
                    for cc in c..<lastCol {
                        occupied[rr][cc] = true
                    }
                }
                c += colSpan
            }
        }
        if header != nil {
            return TableGridData(header: grid.first ?? [], rows: Array(grid.dropFirst()), columnCount: columns)
        }
        return TableGridData(header: nil, rows: grid, columnCount: columns)
    }
}
