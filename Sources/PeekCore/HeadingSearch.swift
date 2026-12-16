import Foundation

public struct SearchHeading: Sendable, Equatable {
    public let column: Int
    public let name: String
    public let token: String
}

public struct HeadingSearch: Sendable {
    public let headings: [SearchHeading]
    private let reserved = CharacterSet(charactersIn: ":=<>")

    public init(_ index: RowIndex) {
        let names = (0..<index.columns).map { index.heading(at: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let counts = Dictionary(grouping: names, by: { $0.lowercased() }).mapValues(\.count)
        let operators = reserved
        headings = names.enumerated().map { column, name in
            // Give duplicate, blank or ambiguous headings an address of their own.
            let needsNumber = name.isEmpty || name.hasPrefix("#") || name.contains("\n") || name.contains("\r")
                || name.rangeOfCharacter(from: operators) != nil || counts[name.lowercased()] != 1
            return SearchHeading(column: column, name: name, token: needsNumber ? "#\(column + 1)" : name)
        }
    }

    public func suggestions(_ prefix: String) -> [SearchHeading] {
        let text = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let key = text.lowercased()
        var matches = [SearchHeading]()
        var partial = [SearchHeading]()
        for heading in headings {
            let name = heading.name.lowercased()
            if heading.token.lowercased() == key {
                matches.insert(heading, at: 0)
            } else if name.hasPrefix(key) || heading.token.lowercased().hasPrefix(key) {
                matches.append(heading)
            } else if name.contains(key) {
                partial.append(heading)
            }
        }
        return matches + partial
    }

    public func heading(named name: String) -> SearchHeading? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.first == "#", let n = Int(key.dropFirst()), n > 0, n <= headings.count { return headings[n - 1] }
        return headings.first { $0.token.caseInsensitiveCompare(key) == .orderedSame }
    }

    public func filter(_ text: String) -> (column: Int, operation: Comparison, value: String)? {
        guard let range = text.rangeOfCharacter(from: reserved),
              let field = heading(named: String(text[..<range.lowerBound])) else { return nil }
        let op: Comparison
        switch text[range] {
        case "=": op = .equals
        case ">": op = .above
        case "<": op = .below
        default: op = .contains
        }
        let value = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (field.column, op, value)
    }
}
