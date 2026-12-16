import Foundation

public typealias Changes = [Int: [Int: String]]

public enum Comparison: String, Sendable, CaseIterable {
    case contains = "Contains", equals = "Equals", excludes = "Does not contain"
    case above = "Greater than", below = "Less than", blank = "Is empty", filled = "Is not empty"
}

public enum Condition: Sendable {
    case rule(Comparison, String)
    case oneOf(Set<String>)

    public init(_ operation: Comparison, _ value: String) { self = .rule(operation, value) }

    func accepts(_ text: String) -> Bool {
        if case .oneOf(let values) = self { return values.contains(text) }
        guard case let .rule(operation, value) = self else { return false }
        switch operation {
        case .contains: return text.range(of: value, options: .caseInsensitive) != nil
        case .excludes: return text.range(of: value, options: .caseInsensitive) == nil
        case .equals: return text.caseInsensitiveCompare(value) == .orderedSame
        case .blank: return text.isEmpty
        case .filled: return !text.isEmpty
        case .above, .below:
            guard let a = numericValue(text), let b = numericValue(value) else { return false }
            return operation == .above ? a > b : a < b
        }
    }
}

public struct Query: Sendable {
    public var sort: Int?
    public var descending = false
    public var numeric = false
    public var group: Int?
    public var conditions = [Int: Condition]()
    public var active: Bool { sort != nil || group != nil || !conditions.isEmpty }
    public init() {}

    public mutating func sortBy(_ column: Int, numeric: Bool, descending direction: Bool? = nil) {
        descending = direction ?? (sort == column && !descending)
        sort = column
        self.numeric = numeric
    }
}

public struct Group: Sendable {
    public let name: String
    public let range: Range<Int>
}
public struct ResultRows: Sendable {
    public let order: [Int]
    public let groups: [Group]

    public func displayed(collapsed: Set<Int>) -> [Int] {
        guard !groups.isEmpty else { return order }
        var rows = [Int]()
        rows.reserveCapacity(order.count + groups.count)
        for (i, group) in groups.enumerated() {
            rows.append(~i)
            if !collapsed.contains(i) { rows.append(contentsOf: order[group.range]) }
        }
        return rows
    }
}

private struct Key {
    let row: Int
    let text: String
    let number: Decimal?
    let group: String
}

public struct ColumnValue: Sendable, Equatable {
    public let text: String
    public let count: Int

    public static func matching(_ search: String, in list: [Self]) throws -> [Self] {
        guard !search.isEmpty else { return list }
        var result = [Self]()
        for (i, value) in list.enumerated() {
            if i & 1023 == 0 { try Task.checkCancellation() }
            if value.text.range(of: search, options: .caseInsensitive) != nil { result.append(value) }
        }
        return result
    }
}

extension Reader {
    // Bounded to small, already resident documents. Use the normal query engine
    // so changing a file's size cannot change the meaning of a filter or sort.
    private func bufferedReader(_ plan: Query, search: String, in index: RowIndex) -> Reader? {
        guard index.final, index.count <= 256, let bytes = index.format.smallFile,
              search.utf8.count <= 128, plan.conditions.count <= 4 else { return nil }
        var resident = Reader(source)
        resident.buffer = bytes
        return resident
    }

    public func bufferedQuery(_ plan: Query, search: String, in index: RowIndex) throws -> ResultRows? {
        guard var resident = bufferedReader(plan, search: search, in: index) else { return nil }
        return try resident.query(plan, search: search, changes: [:], in: index)
    }

    public func bufferedSortOrders(_ plan: Query, search: String, in index: RowIndex) throws -> SortOrders? {
        guard let column = plan.sort, plan.group == nil,
              var resident = bufferedReader(plan, search: search, in: index) else { return nil }
        return try resident.sortOrders(column: column, numeric: plan.numeric, conditions: plan.conditions,
                                       search: search, changes: [:], in: index)
    }

    // Both the grid and the value picker use the same source rows and pending edits.
    private mutating func visit(_ conditions: [Int:Condition], candidates: [Int]?,
                                changes: Changes, index: RowIndex,
                                consume: (Int, (Int) -> String) -> Void) throws {
        for i in 0..<(candidates?.count ?? index.count) {
            if i & 1023 == 0 { try Task.checkCancellation() }
            let row = candidates?[i] ?? i
            let values = try fields(row, in: index)
            let edits = changes[row]
            func value(_ column: Int) -> String {
                edits?[column] ?? (values.indices.contains(column) ? values[column] : "")
            }
            if conditions.allSatisfy({ $0.value.accepts(value($0.key)) }) { consume(row, value) }
        }
        try Task.checkCancellation()
        try source.verify()
    }

    mutating func visitColumn(_ column: Int, conditions: [Int:Condition], search: String,
                              changes: Changes, index: RowIndex, consume: (Int, String) -> Void) throws {
        let rows = search.isEmpty ? nil : try matching(search, in: index, changes: changes)
        if conditions.count > 1 {
            try visit(conditions, candidates: rows, changes: changes, index: index) { row, value in
                consume(row, value(column))
            }
            return
        }
        let condition = conditions.first
        for i in 0..<(rows?.count ?? index.count) {
            if i & 1023 == 0 { try Task.checkCancellation() }
            let row = rows?[i] ?? i
            if let (filterColumn, filter) = condition {
                let value = try changes[row]?[filterColumn] ?? field(filterColumn, row: row, in: index)
                guard filter.accepts(value) else { continue }
                if filterColumn == column { consume(row, value); continue }
            }
            let key = try changes[row]?[column] ?? field(column, row: row, in: index)
            consume(row, key)
        }
        try source.verify()
    }

    public mutating func columnValues(_ column: Int, plan: Query, search: String,
                                      changes: Changes, in index: RowIndex) throws -> [ColumnValue] {
        var conditions = plan.conditions
        var counts = [String:Int]()
        // Ignore the column's own restriction so it can be broadened again.
        // Keep checked entries even if another filter currently excludes them.
        if case .oneOf(let existing) = conditions.removeValue(forKey: column) {
            for text in existing { counts[text] = 0 }
        }
        try visitColumn(column, conditions: conditions, search: search, changes: changes, index: index) { _, value in
            counts[value, default: 0] += 1
        }
        var list = counts.map { ColumnValue(text: $0.key, count: $0.value) }
        var comparisons = 0
        try list.sort {
            comparisons &+= 1
            if comparisons & 16383 == 0 { try Task.checkCancellation() }
            return $0.text < $1.text
        }
        return list
    }

    public mutating func query(_ plan: Query, search: String, changes: Changes, in index: RowIndex) throws -> ResultRows {
        if plan.sort == nil, plan.group == nil, plan.conditions.count == 1, let column = plan.conditions.keys.first {
            var filtered = [Int]()
            try visitColumn(column, conditions: plan.conditions, search: search, changes: changes, index: index) {
                row, _ in filtered.append(row)
            }
            return ResultRows(order: filtered, groups: [])
        }
        let candidates: [Int]? = search.isEmpty ? nil : try matching(search, in: index, changes: changes)
        if !plan.active { return ResultRows(order: candidates ?? Array(0..<index.count), groups: []) }
        var keys = [Key]()
        var order = [Int]()
        try visit(plan.conditions, candidates: candidates, changes: changes, index: index) { row, value in
            if plan.sort == nil && plan.group == nil { order.append(row); return }
            let text = plan.sort.map(value) ?? ""
            keys.append(Key(row: row, text: text, number: plan.numeric ? numericValue(text) : nil,
                            group: plan.group.map(value) ?? ""))
        }
        guard !keys.isEmpty else { return ResultRows(order: order, groups: []) }
        var comparisons = 0
        try keys.sort { a, b in
            comparisons &+= 1
            if comparisons & 16383 == 0 { try Task.checkCancellation() }
            if a.group != b.group {
                if plan.group == plan.sort && plan.numeric {
                    if let x = a.number, let y = b.number, x != y { return plan.descending ? x > y : x < y }
                    if (a.number == nil) != (b.number == nil) { return a.number != nil }
                }
                return plan.group == plan.sort && plan.descending ? a.group > b.group : a.group < b.group
            }
            if a.text.isEmpty != b.text.isEmpty { return !a.text.isEmpty }
            if let x = a.number, let y = b.number {
                if x == y { return a.row < b.row }
                return plan.descending ? x > y : x < y
            }
            if (a.number == nil) != (b.number == nil) { return a.number != nil }
            if a.text == b.text { return a.row < b.row }
            let comparison = a.text.caseInsensitiveCompare(b.text)
            if comparison == .orderedSame { return a.row < b.row }
            return comparison == (plan.descending ? .orderedDescending : .orderedAscending)
        }
        order = keys.map(\.row)
        var groups = [Group]()
        if plan.group != nil {
            var start = 0
            for i in 1...keys.count {
                if i == keys.count || keys[start].group != keys[i].group {
                    groups.append(Group(name: keys[start].group, range: start..<i))
                    start = i
                }
            }
        }
        return ResultRows(order: order, groups: groups)
    }
}
