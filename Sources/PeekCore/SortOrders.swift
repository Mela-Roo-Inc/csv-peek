import Foundation

// Both directions share one scan. For a tie, source order is preserved in
// either direction. Non-numeric entries follow numbers and blanks stay last.
public struct SortOrders: Sendable {
    public let ascending: ResultRows
    public let descending: ResultRows

    public func rows(descending: Bool) -> ResultRows {
        descending ? self.descending : ascending
    }
}

private struct Entry<T> {
    let key: T
    let row: Int
}

private struct OrdersBuilder {
    var ascending = [Int]()
    var descending = [Int]()

    mutating func append<T>(_ entries: inout [Entry<T>], compare: (T, T) -> ComparisonResult) throws {
        guard !entries.isEmpty else { return }
        var comparisons = 0
        // Swift's stable sort maintains input order within equal-key runs.
        try entries.sort { a, b in
            comparisons &+= 1
            if comparisons & 16383 == 0 { try Task.checkCancellation() }
            return compare(a.key, b.key) == .orderedAscending
        }
        var start = 0
        for i in entries.indices {
            if i & 4095 == 0 { try Task.checkCancellation() }
            ascending.append(entries[i].row)
            if i == entries.count - 1 || compare(entries[i].key, entries[i + 1].key) != .orderedSame {
                // Walk each run backwards here, then reverse the segment once.
                for j in stride(from: i, through: start, by: -1) { descending.append(entries[j].row) }
                start = i + 1
            }
        }
        descending[(descending.count - entries.count)...].reverse()
    }
}

extension Reader {
    public mutating func sortOrders(column: Int, numeric: Bool, conditions: [Int:Condition],
                                    search: String, changes: Changes, in index: RowIndex,
                                    filteredRows: ResultRows? = nil) throws -> SortOrders {
        if numeric, let keys = index.numeric[column], changes.values.allSatisfy({ $0[column] == nil }) {
            var rows: [Int]?
            if let filteredRows, filteredRows.groups.isEmpty {
                // A previous filter can be reused only in source order.
                var last = -1
                if filteredRows.order.allSatisfy({ row in
                    defer { last = row }
                    return row > last && row < index.count
                }) { rows = filteredRows.order }
            }
            if rows == nil && (!conditions.isEmpty || !search.isEmpty) {
                var filter = Query()
                filter.conditions = conditions
                rows = try query(filter, search: search, changes: changes, in: index).order
            }
            let orders = try keys.orders(rows: rows)
            try source.verify()
            return orders
        }
        var text = [Entry<String>]()
        var integers = [Entry<Int64>]()
        var decimals = [Entry<Decimal>]()
        var blanks = [Int]()
        var allASCII = true
        try visitColumn(column, conditions: conditions, search: search, changes: changes, index: index) { row, value in
            if value.isEmpty {
                blanks.append(row)
            } else if numeric, value.utf8.count <= 18, let number = Int64(value) {
                if decimals.isEmpty {
                    integers.append(Entry(key: number, row: row))
                } else {
                    decimals.append(Entry(key: Decimal(number), row: row))
                }
            } else if numeric, let number = numericValue(value) {
                // Promote once, in source order, so e.g. 2 and 2.00 stay tied.
                if !integers.isEmpty {
                    decimals.reserveCapacity(integers.count + 1)
                    for item in integers { decimals.append(Entry(key: Decimal(item.key), row: item.row)) }
                    integers.removeAll(keepingCapacity: false)
                }
                decimals.append(Entry(key: number, row: row))
            } else {
                if allASCII { allASCII = value.utf8.allSatisfy { $0 < 128 } }
                text.append(Entry(key: value, row: row))
            }
        }
        try Task.checkCancellation()
        let count = text.count + integers.count + decimals.count + blanks.count
        var result = OrdersBuilder()
        result.ascending.reserveCapacity(count)
        result.descending.reserveCapacity(count)
        if decimals.isEmpty {
            try result.append(&integers) { a, b in
                a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
            }
        } else {
            try result.append(&decimals) { a, b in
                a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
            }
        }
        if allASCII {
            for i in text.indices {
                if i & 4095 == 0 { try Task.checkCancellation() }
                text[i] = Entry(key: text[i].key.lowercased(), row: text[i].row)
            }
            try result.append(&text) { a, b in
                a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
            }
        } else {
            try result.append(&text) { $0.caseInsensitiveCompare($1) }
        }
        result.ascending.append(contentsOf: blanks)
        result.descending.append(contentsOf: blanks)
        try Task.checkCancellation()
        return SortOrders(ascending: ResultRows(order: result.ascending, groups: []),
                          descending: ResultRows(order: result.descending, groups: []))
    }
}
