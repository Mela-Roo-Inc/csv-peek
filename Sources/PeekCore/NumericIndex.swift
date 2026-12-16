import Foundation

// Dense columns retain source-ordered keys for counting sort on demand.
// Sparse columns would need enormous bucket tables. Index their ordering
// once at open and keep compact 32-bit row IDs, including stable ties.
enum NumericIndex: Sendable {
    case buckets(keys: [UInt32], blank: Int)
    case sparse(ascending: [UInt32], descending: [UInt32])

    func orders(rows: [Int]?) throws -> SortOrders {
        switch self {
        case .buckets(let keys, let blank):
            return try Self.countingSort(keys: keys, blank: blank, rows: rows)
        case .sparse(let up, let down):
            var included = [Bool]()
            if let rows {
                included = [Bool](repeating: false, count: up.count)
                for row in rows { included[row] = true }
            }
            func materialize(_ ids: [UInt32]) -> ResultRows {
                guard let rows else { return ResultRows(order: ids.map(Int.init), groups: []) }
                var result = [Int]()
                result.reserveCapacity(rows.count)
                for id in ids where included[Int(id)] { result.append(Int(id)) }
                return ResultRows(order: result, groups: [])
            }
            try Task.checkCancellation()
            let ascending = materialize(up)
            try Task.checkCancellation()
            return SortOrders(ascending: ascending, descending: materialize(down))
        }
    }

    static func sparseOrder(_ values: [Int64]) throws -> Self {
        var up = Array(0..<UInt32(values.count))
        var comparisons = 0
        try up.sort {
            comparisons &+= 1
            if comparisons & 65535 == 0 { try Task.checkCancellation() }
            return values[Int($0)] < values[Int($1)]
        }
        var end = up.count
        while end > 0 && values[Int(up[end - 1])] == .max { end -= 1 }
        let blanks = end
        var down = [UInt32]()
        down.reserveCapacity(up.count)
        while end > 0 {
            if end & 16383 == 0 { try Task.checkCancellation() }
            let key = values[Int(up[end - 1])]
            var start = end - 1
            while start > 0 && values[Int(up[start - 1])] == key { start -= 1 }
            for i in start..<end { down.append(up[i]) }
            end = start
        }
        down.append(contentsOf: up[blanks...])
        return .sparse(ascending: up, descending: down)
    }

    private static func countingSort(keys: [UInt32], blank: Int, rows: [Int]?) throws -> SortOrders {
        // The caller supplies source-ordered matches when filtering.
        let n = rows?.count ?? keys.count
        var ends = [Int](repeating: 0, count: blank + 1)
        for i in 0..<n {
            if i & 65535 == 0 { try Task.checkCancellation() }
            ends[Int(keys[rows?[i] ?? i])] &+= 1
        }
        var start = 0
        for i in ends.indices {
            let count = ends[i]
            ends[i] = start
            start &+= count
        }
        // Scatter in source order. Every input has one unique destination.
        let order = [UInt32](unsafeUninitializedCapacity: n) { output, size in
            for i in 0..<n {
                let row = rows?[i] ?? i
                let key = Int(keys[row])
                output[ends[key]] = UInt32(row)
                ends[key] &+= 1
            }
            size = n
        }
        try Task.checkCancellation()
        let ascending = order.map(Int.init)
        var descending = [Int]()
        descending.reserveCapacity(n)
        for bucket in (0..<blank).reversed() {
            let lower = bucket == 0 ? 0 : ends[bucket - 1]
            for i in lower..<ends[bucket] { descending.append(Int(order[i])) }
        }
        descending.append(contentsOf: ascending[ends[blank - 1]...])
        try Task.checkCancellation()
        return SortOrders(ascending: ResultRows(order: ascending, groups: []),
                          descending: ResultRows(order: descending, groups: []))
    }
}

// Restrict the extra memory at open to four sampled numeric columns and 128 MiB
// of 64-bit working keys. Unrepresentable columns keep the general Decimal path.
struct NumericBuilder {
    private struct Column {
        let position: Int
        var values = [Int64]()
        var minimum = Int64.max
        var maximum = Int64.min
        var divisor: Int64 = 1_000_000
        var valid = true

        mutating func append(_ raw: UnsafeRawBufferPointer) {
            guard valid else { return }
            var start = 0, end = raw.count
            if end >= 2, raw[0] == 34, raw[end - 1] == 34 { start += 1; end -= 1 }
            if start == end { values.append(.max); return }
            let negative = raw[start] == 45
            if negative || raw[start] == 43 { start += 1 }
            let currency = start < end && raw[start] == 36
            if currency { start += 1 }
            if !currency && start < end && raw[end - 1] == 37 { end -= 1 }
            let digits = start
            var value: Int64 = 0
            while start < end, (48...57).contains(raw[start]) {
                value = value &* 10 &+ Int64(raw[start] - 48)
                start += 1
            }
            guard (1...12).contains(start - digits) else { valid = false; return }
            var scale: Int64 = 1_000_000
            if start < end, raw[start] == 46 {
                start += 1
                let fraction = start
                while start < end, (48...57).contains(raw[start]) {
                    value = value &* 10 &+ Int64(raw[start] - 48)
                    start += 1
                    scale /= 10
                }
                guard (1...6).contains(start - fraction) else { valid = false; return }
                divisor = min(divisor, scale)
            }
            guard start == end else { valid = false; return }
            let scaled = (negative ? -value : value) * scale
            minimum = min(minimum, scaled)
            maximum = max(maximum, scaled)
            values.append(scaled)
        }

        func finish() throws -> NumericIndex? {
            guard valid, maximum >= minimum else { return nil }
            let range = (maximum - minimum) / divisor
            guard range <= 1_048_576 else { return try .sparseOrder(values) }
            let blank = UInt32(range + 1)
            let keys = values.map { $0 == Int64.max ? blank : UInt32(($0 - minimum) / divisor) }
            return .buckets(keys: keys, blank: Int(blank))
        }
    }

    private var columns: [Column]
    private var skipHeader: Bool
    private var start: Int
    private let separator: UInt8
    private var count = 0

    init(format: Format) {
        let positions = format.predictions.indices.filter { format.predictions[$0].style.numeric }
        columns = positions.prefix(4).map { Column(position: $0) }
        start = format.start
        skipHeader = format.header
        separator = format.delimiter.rawValue
    }

    mutating func consume(_ bytes: Data, offset: Int, ends: [Int], source: Source) throws {
        guard !columns.isEmpty else { return }
        count += ends.count
        while count * columns.count > (128 << 20) / MemoryLayout<Int64>.stride { columns.removeLast() }
        guard !columns.isEmpty else { return }
        try bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for end in ends {
                defer { start = end }
                if skipHeader { skipHeader = false; continue }
                if start < offset {
                    // One record straddles this read boundary.
                    try source.read(start..<end).withUnsafeBytes { consumeRecord($0) }
                } else {
                    consumeRecord(UnsafeRawBufferPointer(rebasing: buffer[(start - offset)..<(end - offset)]))
                }
            }
        }
        columns.removeAll { !$0.valid }
    }

    private mutating func consumeRecord(_ bytes: UnsafeRawBufferPointer) {
        var end = bytes.count
        if end > 0 && bytes[end - 1] == 10 { end -= 1 }
        if end > 0 && bytes[end - 1] == 13 { end -= 1 }
        var start = 0, column = 0
        for i in columns.indices {
            let target = columns[i].position
            while column < target, start <= end {
                start = Fields.span(bytes, start: start, end: end, separator: separator).end + 1
                column += 1
            }
            let first = min(start, end)
            let last = Fields.span(bytes, start: first, end: end, separator: separator).end
            columns[i].append(UnsafeRawBufferPointer(rebasing: bytes[first..<last]))
            start = last + 1
            column += 1
        }
    }

    func finish() throws -> [Int:NumericIndex] {
        var indices = [Int:NumericIndex]()
        for column in columns {
            try Task.checkCancellation()
            indices[column.position] = try column.finish()
        }
        return indices
    }
}
