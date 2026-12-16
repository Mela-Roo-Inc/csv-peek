import PeekCore

// A display page only owns previews for the columns in view. Edits, copying,
// inspection and saving always go through the original fields in Viewer.
struct GridPage: Sendable {
    var columns = 0..<0
    var records = [Int: [String]]()

    func value(row: Int, column: Int) -> String? {
        guard columns.contains(column), let fields = records[row] else { return nil }
        let i = column - columns.lowerBound
        return fields.indices.contains(i) ? fields[i] : ""
    }

    func loading(rows: [Int], columns: Range<Int>, source: Source, index: RowIndex) throws -> Self {
        var page = GridPage(columns: columns)
        var reader = Reader(source, viewport: true)
        page.records.reserveCapacity(rows.count)
        for row in rows {
            try Task.checkCancellation()
            if self.columns == columns, let old = records[row] {
                page.records[row] = old
            } else {
                let fields = try reader.fields(row, in: index)
                let slice = fields[columns.clamped(to: fields.indices)]
                page.records[row] = slice.map { $0.utf8.count > 4096 ? Viewer.preview($0) : $0 }
            }
        }
        try source.verify()
        return page
    }
}
