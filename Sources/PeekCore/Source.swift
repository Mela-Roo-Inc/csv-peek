import Foundation
import Darwin

public enum FileProblem: LocalizedError {
    case notFile, changed, invalidUTF16, oversized, binary
    public var errorDescription: String? {
        switch self {
        case .notFile: "Choose a regular file."
        case .changed: "The file changed while open. Choose File → Reload to read it again."
        case .invalidUTF16: "The UTF-16 file ends partway through a character."
        case .oversized: "A record exceeds 32 MB. Check the separator and quotation marks."
        case .binary: "This looks like a binary file. Choose a CSV or tab-separated text file."
        }
    }
}

// The descriptor stays open for the lifetime of a document. Positional reads have
// independent cursors and return a short read if another program truncates it.
public final class Source: Sendable {
    private let fd: Int32
    let path: URL
    private let original: stat
    public let size: Int
    public init(_ url: URL) throws {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NONBLOCK) } ?? -1
        }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(descriptor)
            throw FileProblem.notFile
        }
        path = url.standardizedFileURL.resolvingSymlinksInPath()
        fd = descriptor
        original = info
        size = Int(info.st_size)
    }
    deinit { Darwin.close(fd) }

    func verifyPath() throws {
        var current = stat()
        guard stat(path.path, &current) == 0, current.st_ino == original.st_ino, current.st_dev == original.st_dev else { throw SaveProblem.external }
    }

    public func verify() throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size == original.st_size,
              info.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec else { throw FileProblem.changed }
    }

    func read(_ range: Range<Int>) throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw FileProblem.changed }
        var output = Data(count: range.count)
        try output.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var position = 0
            while position < range.count {
                let count = pread(fd, base + position, range.count - position, off_t(range.lowerBound + position))
                if count < 0 && errno == EINTR { continue }
                if count < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                guard count > 0 else { throw FileProblem.changed }
                position += count
            }
        }
        return output
    }
}

public enum Delimiter: UInt8, CaseIterable, Sendable {
    case comma = 44, tab = 9, semicolon = 59, pipe = 124
    public var label: String {
        switch self {
        case .comma: "Comma"
        case .tab: "Tab"
        case .semicolon: "Semicolon"
        case .pipe: "Pipe"
        }
    }
}

public enum Encoding: String, CaseIterable, Sendable {
    case utf8 = "UTF-8", windows = "Windows-1252", little = "UTF-16 LE", big = "UTF-16 BE"
    var width: Int { self == .little || self == .big ? 2 : 1 }
    func decode(_ bytes: UnsafeRawBufferPointer) -> String {
        switch self {
        case .utf8: return String(decoding: bytes, as: UTF8.self)
        case .windows: return String(bytes: bytes, encoding: .windowsCP1252) ?? String(decoding: bytes, as: UTF8.self)
        case .little, .big:
            let encoding: String.Encoding = self == .little ? .utf16LittleEndian : .utf16BigEndian
            return String(bytes: bytes, encoding: encoding) ?? String(decoding: stride(from: 0, to: bytes.count-1, by: 2).map {
                let value = bytes.loadUnaligned(fromByteOffset: $0, as: UInt16.self)
                return self == .little ? value.littleEndian : value.bigEndian
            }, as: UTF16.self)
        }
    }
}

public struct Options: Sendable {
    public var delimiter: Delimiter?
    public var encoding: Encoding?
    public var header: Bool?
    public init() {}
}

public struct Format: Sendable {
    public let delimiter: Delimiter
    public let encoding: Encoding
    public let start: Int
    public let header: Bool
    public let sample: [[String]]
    public let predictions: [Prediction]
    // Keep the exact CSV bytes for small documents so matching still works on
    // delimiters, escaped quotes and original encodings, even on the fast path.
    let smallFile: Data?
    public static let columnLimit = 1024
    static let recordLimit = 32 * 1024 * 1024

    public static func inspect(_ source: Source, options: Options = Options()) throws -> Format {
        let prefix = try source.read(0..<min(source.size, 131072))
        var skip = 0
        let detected: Encoding
        if prefix.starts(with: [239,187,191]) { detected = .utf8; skip = 3 }
        else if prefix.starts(with: [255,254]) { detected = .little; skip = 2 }
        else if prefix.starts(with: [254,255]) { detected = .big; skip = 2 }
        else if prefix.contains(0) && options.encoding == nil { throw FileProblem.binary }
        else {
            // A sample may end partway through a UTF-8 sequence.
            let tail = prefix.count < source.size ? min(3, prefix.count) : 0
            detected = (0...tail).contains { String(data: prefix.dropLast($0), encoding: .utf8) != nil } ? .utf8 : .windows
        }
        let encoding = options.encoding ?? detected
        if encoding != detected { skip = 0 }
        if (source.size-skip) % encoding.width != 0 { throw FileProblem.invalidUTF16 }
        let bytes = prefix.dropFirst(skip)
        var separator: Delimiter?
        if bytes.count >= encoding.width * 6 {
            let line = bytes.prefix(encoding.width * 7).withUnsafeBytes { encoding.decode($0) }
            let chars = Array(line.utf8)
            if line.lowercased().hasPrefix("sep="), chars.count >= 6,
               let sep = Delimiter(rawValue: chars[4]), chars[5] == 10 || chars[5] == 13 {
                separator = sep
                skip += (chars[5] == 13 && chars.count > 6 && chars[6] == 10 ? 7 : 6) * encoding.width
            }
        }
        let sampleBytes = prefix.dropFirst(skip)
        let candidates = (options.delimiter ?? separator).map { [$0] } ?? Delimiter.allCases
        var chosen = candidates[0]
        var score = -1.0
        for candidate in candidates {
            var scanner = Scanner(start: skip, delimiter: candidate, encoding: encoding)
            let chunk = try scanner.scan(sampleBytes, at: skip, final: true, sample: true)
            let counts = chunk.widths.filter { $0 > 1 }
            let mode = Dictionary(grouping: counts, by: { $0 }).mapValues(\.count).values.max() ?? 0
            let rating = Double(mode) / Double(max(1, chunk.widths.count)) + Double(counts.count) * 0.001
                + Double(min(64, counts.max() ?? 1)) * 0.00001
            if rating > score { chosen = candidate; score = rating }
        }
        var scanner = Scanner(start: skip, delimiter: chosen, encoding: encoding)
        let block = try scanner.scan(sampleBytes, at: skip, final: prefix.count == source.size, sample: true)
        var rows = [[String]]()
        var cursor = skip
        for end in block.ends.prefix(129) {
            rows.append(Fields.parse(prefix[cursor..<end], delimiter: chosen, encoding: encoding))
            cursor = end
        }
        let header = options.header ?? Self.detectHeader(rows, partial: cursor < source.size)
        let data = rows.dropFirst(header ? 1 : 0)
        let predictions = (0..<(rows.map(\.count).max() ?? 0)).map { column in
            let label = header && rows[0].indices.contains(column) ? rows[0][column] : ""
            return Prediction.infer(heading: label, values: data.compactMap { $0.indices.contains(column) ? $0[column] : nil })
        }
        return Format(delimiter: chosen, encoding: encoding, start: skip, header: header, sample: rows, predictions: predictions,
                      smallFile: source.size <= 32 << 10 ? prefix : nil)
    }

    private static func detectHeader(_ rows: [[String]], partial: Bool) -> Bool {
        guard let first = rows.first, rows.count > 1 || partial, !first.isEmpty else { return false }
        let names = first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let filled = names.filter { !$0.isEmpty }
        guard !filled.isEmpty, Set(filled).count == filled.count,
              filled.allSatisfy({ $0.count <= 100 && $0.first?.isNumber != true && !$0.contains("@") && !$0.contains("\n") }) else { return false }
        let common: Set<String> = ["date","time","name","first","last","id","email","address","city","state","zip","country","county","code","price","amount","notes","number","value","type","title","description","status","total","count","year","phone","category","region","product","quantity","sales","item","contact","company"]
        if filled.contains(where: { $0.split(whereSeparator: { !$0.isLetter }).contains { common.contains(String($0)) } }) { return true }
        let data = rows.dropFirst()
        for (i, name) in names.enumerated() where !name.isEmpty {
            if data.prefix(12).contains(where: { $0.indices.contains(i) && $0[i].first?.isNumber == true }) { return true }
        }
        return names.count > 1 && filled.allSatisfy { $0.contains("_") || $0 == $0.uppercased() }
            && data.contains { $0.contains { $0 != $0.uppercased() } }
    }
}
