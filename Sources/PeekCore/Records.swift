import Foundation

public struct Batch: Sendable {
    var numeric = [Int:NumericIndex]()
    var ends = [Int]()
    var widths = [Int]()
    var widest = 0
    var unclosed = false
    public fileprivate(set) var scanned = 0
    public fileprivate(set) var final = false
}

// Record framing uses byte offsets, including line terminators. The scanner carries
// quote, delimiter and CR state across reads, even between two escaped quotes.
struct Scanner {
    var start: Int
    let delimiter: Delimiter
    let encoding: Encoding
    private var quoted = false
    private var atStart = true
    private var afterQuote = false
    private var pendingCR = false
    private var columns = 1

    init(start: Int, delimiter: Delimiter, encoding: Encoding) {
        self.start = start
        self.delimiter = delimiter
        self.encoding = encoding
    }

    private mutating func emit(_ end: Int, into batch: inout Batch, sample: Bool) throws {
        guard end - start <= Format.recordLimit else { throw FileProblem.oversized }
        batch.ends.append(end)
        batch.widest = max(batch.widest, columns)
        if sample { batch.widths.append(columns) }
        start = end
        columns = 1
        atStart = true
        afterQuote = false
        pendingCR = false
    }

    mutating func scan(_ bytes: Data, at offset: Int, final: Bool, sample: Bool = false) throws -> Batch {
        var batch = Batch()
        batch.scanned = offset + bytes.count
        batch.final = final
        try bytes.withUnsafeBytes { buffer in
            if encoding.width == 1 {
                try consume(buffer, offset, &batch, sample, type: UInt8.self)
            } else {
                try consume(buffer, offset, &batch, sample, type: UInt16.self)
            }
        }
        if final && start < batch.scanned {
            batch.unclosed = quoted
            try emit(batch.scanned, into: &batch, sample: sample)
        }
        if batch.scanned - start > Format.recordLimit { throw FileProblem.oversized }
        return batch
    }

    private mutating func consume<T: FixedWidthInteger & UnsignedInteger>(_ bytes: UnsafeRawBufferPointer,
        _ offset: Int, _ batch: inout Batch, _ sample: Bool, type: T.Type) throws {
        let width = MemoryLayout<T>.size
        let shift = encoding == .big ? 8 : 0
        let separator = T(delimiter.rawValue) << shift
        let quote = T(34) << shift, cr = T(13) << shift, lf = T(10) << shift
        var i = 0
        while i < bytes.count {
            let byte = bytes.loadUnaligned(fromByteOffset: i, as: T.self)
            if pendingCR {
                try emit(offset + i + (byte == lf ? width : 0), into: &batch, sample: sample)
                if byte == lf { i += width; continue }
            }
            i += width
            if quoted {
                if byte == quote { quoted = false; afterQuote = true }
            } else if byte == separator {
                columns += 1
                atStart = true
                afterQuote = false
            } else if byte == lf {
                try emit(offset + i, into: &batch, sample: sample)
            } else if byte == cr {
                pendingCR = true
            } else {
                if byte == quote && (atStart || afterQuote) { quoted = true }
                atStart = false
                afterQuote = false
            }
        }
    }
}

public struct RowIndex: Sendable {
    public let format: Format
    private(set) var numeric = [Int:NumericIndex]()
    private var ends = [Int]()
    public private(set) var widest = 0
    public private(set) var scanned = 0
    public private(set) var unclosed = false
    public private(set) var final = false
    public var count: Int { max(0, ends.count - (format.header ? 1 : 0)) }
    public var columns: Int { min(Format.columnLimit, widest) }

    public init(format: Format) { self.format = format }
    public mutating func append(_ batch: Batch) {
        if batch.final { numeric = batch.numeric }
        ends.append(contentsOf: batch.ends)
        widest = max(widest, batch.widest)
        scanned = batch.scanned
        final = batch.final
        unclosed = batch.unclosed
    }
    func range(for row: Int) -> Range<Int> {
        let i = row + (format.header ? 1 : 0)
        return (i > 0 ? ends[i - 1] : format.start)..<ends[i]
    }
    public func heading(at column: Int) -> String {
        if format.header, let first = format.sample.first, first.indices.contains(column), !first[column].isEmpty {
            return first[column]
        }
        return "Column \(column + 1)"
    }

    public static func build(source: Source, format: Format, blockSize: Int = 4 << 20,
                             publish: (Batch) async -> Void) async throws {
        var scanner = Scanner(start: format.start, delimiter: format.delimiter, encoding: format.encoding)
        var numbers = source.size >= 1 << 20 && format.encoding.width == 1 ? NumericBuilder(format: format) : nil
        var offset = format.start
        let width = format.encoding.width
        let size = max(width, blockSize / width * width)
        repeat {
            try Task.checkCancellation()
            let step = offset == format.start ? min(size, 131072) : size
            let end = offset + min(step, source.size - offset)
            let bytes: Data
            if let cached = format.smallFile { bytes = cached[offset..<end] }
            else { bytes = try source.read(offset..<end) }
            var batch = try scanner.scan(bytes, at: offset, final: end == source.size)
            try numbers?.consume(bytes, offset: offset, ends: batch.ends, source: source)
            if batch.final {
                batch.numeric = try numbers?.finish() ?? [:]
                try source.verify()
            }
            await publish(batch)
            offset = end
        } while offset < source.size
    }
}

enum Fields {
    static func span(_ buffer: UnsafeRawBufferPointer, start: Int, end: Int, separator: UInt8)
        -> (end: Int, quoted: Bool, closing: Int?, escaped: Bool) {
        var i = start
        let quoted = i < end && buffer[i] == 34
        var closing: Int?
        var escaped = false
        if quoted {
            i += 1
            while i < end {
                if buffer[i] == 34 {
                    if i + 1 < end && buffer[i + 1] == 34 { i += 2; escaped = true; continue }
                    closing = i
                    i += 1
                    break
                }
                i += 1
            }
        }
        while i < end && buffer[i] != separator { i += 1 }
        return (i, quoted, closing, escaped)
    }

    static func parse(_ bytes: Data, delimiter: Delimiter, encoding: Encoding, only: Int? = nil) -> [String] {
        // Keep the normal UTF-8 path allocation-free until a field is materialized.
        if encoding.width == 2 {
            let string = bytes.withUnsafeBytes { encoding.decode($0) }
            return parse(Data(string.utf8), delimiter: delimiter, encoding: .utf8, only: only)
        }
        return bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var end = buffer.count
            if end > 0 && buffer[end - 1] == 10 { end -= 1 }
            if end > 0 && buffer[end - 1] == 13 { end -= 1 }
            var result = [String]()
            var column = 0
            var i = 0
            repeat {
                let start = i
                let span = span(buffer, start: i, end: end, separator: delimiter.rawValue)
                let (quoted, closing, escaped) = (span.quoted, span.closing, span.escaped)
                i = span.end
                // Skip decoding unrelated fields when scanning a single sort/filter key.
                if let only, column < only {
                    column += 1
                    i += 1
                    continue
                }
                let range = (start + (quoted ? 1 : 0))..<(closing ?? i)
                var field = encoding.decode(UnsafeRawBufferPointer(rebasing: buffer[range]))
                if escaped { field = field.replacingOccurrences(of: "\"\"", with: "\"") }
                if let closing, closing + 1 < i {
                    field += encoding.decode(UnsafeRawBufferPointer(rebasing: buffer[(closing + 1)..<i]))
                }
                result.append(field)
                if only != nil { break }
                i += 1
            } while i <= end && result.count < Format.columnLimit
            return result
        }
    }
}

// One contiguous read-ahead cache per consumer. The viewport and background
// filter never contend for the same buffer or seek a shared file handle.
public struct Reader: Sendable {
    let source: Source
    var buffer = Data()
    var offset = 0
    private let viewport: Bool

    public init(_ source: Source, viewport: Bool = false) {
        self.source = source
        self.viewport = viewport
    }

    private mutating func bytes(_ row: Int, _ index: RowIndex) throws -> Data {
        let range = index.range(for: row)
        if range.lowerBound < offset || range.upperBound > offset + buffer.count {
            try source.verify()
            // A range sorted by a different column may jump to unrelated file
            // offsets on every row. Read a small aligned page in either direction
            // for display, keeping longer sequential reads for scans and exports.
            let start = viewport ? range.lowerBound & ~16383 : range.lowerBound
            let length = min(source.size - start, max(viewport ? 16384 : 256 << 10, range.upperBound - start))
            buffer = try source.read(start..<(start + length))
            offset = start
        }
        return buffer[(range.lowerBound - offset)..<(range.upperBound - offset)]
    }
    public mutating func fields(_ row: Int, in index: RowIndex) throws -> [String] {
        try Fields.parse(bytes(row, index), delimiter: index.format.delimiter, encoding: index.format.encoding)
    }
    mutating func field(_ column: Int, row: Int, in index: RowIndex) throws -> String {
        let sample = row + (index.format.header ? 1 : 0)
        if index.format.sample.indices.contains(sample) {
            let fields = index.format.sample[sample]
            return fields.indices.contains(column) ? fields[column] : ""
        }
        return try Fields.parse(bytes(row, index), delimiter: index.format.delimiter,
                                encoding: index.format.encoding, only: column).first ?? ""
    }

    private static func containsASCII(_ raw: UnsafeRawBufferPointer, key: [UInt8]) -> Bool {
        guard raw.count >= key.count else { return false }
        func fold(_ n: UInt8) -> UInt8 { n >= 65 && n <= 90 ? n + 32 : n }
        for i in 0...(raw.count - key.count) where fold(raw[i]) == key[0] {
            var j = 1
            while j < key.count && fold(raw[i + j]) == key[j] { j += 1 }
            if j == key.count { return true }
        }
        return false
    }

    public mutating func matching(_ query: String, in index: RowIndex, changes: Changes = [:]) throws -> [Int] {
        var matches = [Int]()
        // Recognize operators only after an actual heading. URLs, times and
        // arbitrary free text continue through the original whole-row search.
        if query.contains(where: { ":=<>".contains($0) }), let field = HeadingSearch(index).filter(query) {
            if field.value.isEmpty { try source.verify(); return Array(0..<index.count) }
            let condition = Condition(field.operation, field.value)
            try visitColumn(field.column, conditions: [:], search: "", changes: changes, index: index) { row, value in
                if condition.accepts(value) { matches.append(row) }
            }
            return matches
        }
        let needle = query.replacingOccurrences(of: "\"", with: "\"\"")
        let key = Array(needle.lowercased().utf8)
        let fast = index.format.encoding.width == 1 && needle.utf8.allSatisfy { $0 < 128 } && !key.isEmpty
        for row in 0..<index.count {
            if row & 1023 == 0 { try Task.checkCancellation() }
            if let edits = changes[row] {
                var values = try fields(row, in: index)
                for (column, text) in edits {
                    if column >= values.count { values += Array(repeating: "", count: column + 1 - values.count) }
                    values[column] = text
                }
                if values.contains(where: { $0.range(of: query, options: .caseInsensitive) != nil }) { matches.append(row) }
                continue
            }
            let found = try bytes(row, index).withUnsafeBytes { raw in
                if fast { return Self.containsASCII(raw, key: key) }
                return index.format.encoding.decode(raw).range(of: needle, options: .caseInsensitive) != nil
            }
            if found { matches.append(row) }
        }
        try source.verify()
        return matches
    }
}
