import PeekCore

// One window owns one cache. Its lifetime is a single set of filters, search
// text, edits and file settings. Changing just the sort keeps the cache alive.
struct SortCache {
    struct Key: Equatable {
        let column: Int
        let numeric: Bool
    }

    // An unsorted filter result is already in stable source order.
    var filteredRows: ResultRows?
    var pending: Key?
    private var entries: [(Key, SortOrders)] = []
    private let maxRows = (128 << 20) / (2 * MemoryLayout<Int>.stride)

    mutating func lookup(_ key: Key) -> SortOrders? {
        guard let i = entries.firstIndex(where: { $0.0 == key }) else { return nil }
        let hit = entries.remove(at: i)
        entries.append(hit)
        return hit.1
    }

    mutating func insert(_ orders: SortOrders, for key: Key) {
        guard orders.ascending.order.count <= maxRows else { return }
        entries.append((key, orders))
        while entries.count > 8 || entries.reduce(0, { $0 + $1.1.ascending.order.count }) > maxRows {
            entries.removeFirst()
        }
    }
}
