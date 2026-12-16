import Foundation
import Darwin

public enum SaveProblem: LocalizedError {
    case external, encoding, unsafeRecord, invalidRow, exportOriginal
    public var errorDescription: String? {
        switch self {
        case .external: "The original file was replaced outside CSV Peek. Use Save As to keep a separate copy."
        case .encoding: "An edit cannot be represented in this file’s encoding. The original file was left unchanged."
        case .unsafeRecord: "Resolve the unclosed quote or column limit before editing this file."
        case .invalidRow: "One of the selected rows or columns is unavailable."
        case .exportOriginal: "Choose a different name for the exported view to keep the full file intact."
        }
    }
}

extension Encoding {
    func encode(_ text: String) throws -> Data {
        let encoding: String.Encoding
        switch self {
        case .utf8: return Data(text.utf8)
        case .windows: encoding = .windowsCP1252
        case .little: encoding = .utf16LittleEndian
        case .big: encoding = .utf16BigEndian
        }
        guard let data = text.data(using: encoding, allowLossyConversion: false),
              String(data: data, encoding: encoding) == text else { throw SaveProblem.encoding }
        return data
    }
}

extension Format {
    func newlineLength(_ data: Data) -> Int {
        let step = encoding.width
        let shift = encoding == .big ? 1 : 0
        var length = 0
        func ends(_ ascii: UInt8) -> Bool {
            guard data.count >= length + step else { return false }
            let i = data.endIndex - length - step
            return data[i + shift] == ascii && (step == 1 || data[i + 1 - shift] == 0)
        }
        if ends(10) { length += step }
        if ends(13) { length += step }
        return length
    }

    // Replace only the edited spans. Even unusual quoting, whitespace, and
    // undecodable bytes in untouched cells are retained verbatim.
    func replacing(_ data: Data, edits: [Int:String]) throws -> Data {
        let step = encoding.width
        let shift = encoding == .big ? 1 : 0
        let end = data.endIndex - newlineLength(data)
        let sep = Character(UnicodeScalar(delimiter.rawValue))
        let separator = try encoding.encode(String(sep))
        var result = Data()
        var cursor = data.startIndex
        var column = 0
        let lastEdit = edits.keys.max() ?? -1
        guard lastEdit < Self.columnLimit && (edits.keys.min() ?? 0) >= 0 else { throw SaveProblem.invalidRow }
        repeat {
            let start = cursor
            var inQuotes = false
            var afterQuote = false
            while cursor < end {
                let char = step == 1 || data[cursor + 1 - shift] == 0 ? data[cursor + shift] : 0
                if inQuotes {
                    if char == 34 { inQuotes = false; afterQuote = true }
                } else if char == delimiter.rawValue { break }
                else {
                    if char == 34 && (cursor == start || afterQuote) { inQuotes = true }
                    afterQuote = false
                }
                cursor += step
            }
            if let text = edits[column] {
                let quoted = text.contains(sep) || text.contains("\"") || text.contains(where: { $0.isNewline }) ||
                    text.first?.isWhitespace == true || text.last?.isWhitespace == true || text.isEmpty
                let encoded = quoted ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
                result.append(try encoding.encode(encoded))
            } else { result.append(data[start..<cursor]) }
            if cursor >= end && column >= lastEdit { break }
            result.append(separator)
            if cursor < end { cursor += step }
            column += 1
        } while true
        result.append(data[end..<data.endIndex])
        guard result.count <= Self.recordLimit else { throw FileProblem.oversized }
        return result
    }
}

extension Source {
    public func save(_ index: RowIndex, changes: Changes, to destination: URL,
                     order: [Int]? = nil, progress: (Double) -> Void = { _ in }) throws {
        guard index.final, !index.unclosed, index.widest <= Format.columnLimit else { throw SaveProblem.unsafeRecord }
        guard changes.keys.allSatisfy({ (0..<index.count).contains($0) }) else { throw SaveProblem.invalidRow }
        try verify()
        let manager = FileManager.default
        let directory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: directory) }
        let staging = directory.appendingPathComponent("contents")
        guard manager.createFile(atPath: staging.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        func copy(_ range: Range<Int>) throws {
            var offset = range.lowerBound
            while offset < range.upperBound {
                try Task.checkCancellation()
                let end = min(offset + (4 << 20), range.upperBound)
                try output.write(contentsOf: read(offset..<end))
                offset = end
                if order == nil { progress(Double(offset) / Double(max(1,size))) }
            }
        }
        if let order {
            try copy(0..<(index.count > 0 ? index.range(for: 0).lowerBound : size))
            var pending = Data()
            var newline = try index.format.encoding.encode("\n")
            if index.count > 1 {
                let first = try read(index.range(for: 0))
                newline = Data(first.suffix(index.format.newlineLength(first)))
            }
            for (i,row) in order.enumerated() {
                if i & 4095 == 0 {
                    try Task.checkCancellation()
                    progress(Double(i) / Double(max(1,order.count)))
                }
                guard row >= 0 && row < index.count else { throw SaveProblem.invalidRow }
                var bytes = try read(index.range(for: row))
                if let edits = changes[row] { bytes = try index.format.replacing(bytes, edits: edits) }
                pending.append(bytes)
                if i + 1 < order.count && index.format.newlineLength(bytes) == 0 { pending.append(newline) }
                if pending.count >= 1 << 20 { try output.write(contentsOf: pending); pending.removeAll(keepingCapacity: true) }
            }
            if !pending.isEmpty { try output.write(contentsOf: pending) }
        } else {
            var cursor = 0
            for row in changes.keys.sorted() {
                let range = index.range(for: row)
                try copy(cursor..<range.lowerBound)
                let bytes = try index.format.replacing(read(range), edits: changes[row] ?? [:])
                try output.write(contentsOf: bytes)
                cursor = range.upperBound
            }
            try copy(cursor..<size)
        }
        try output.synchronize()
        try output.close()
        try Task.checkCancellation()
        try verify()
        let overwritingSource = destination.standardizedFileURL.resolvingSymlinksInPath() == path
        if overwritingSource {
            guard order == nil else { throw SaveProblem.exportOriginal }
            try verifyPath()
        }
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: destination)
        }
        progress(1)
    }
}
