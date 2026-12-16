import Foundation

public enum DisplayStyle: String, CaseIterable, Sendable {
    case original = "Text"
    case identifier = "Identifier"
    case number = "Number"
    case money = "Currency"
    case percent = "Percent"
    case fraction = "Fraction to percent"
    case date = "Date"
    case phone = "Phone"
    case status = "Status"

    public var numeric: Bool { [.number,.money,.percent,.fraction].contains(self) }

    public var symbol: String {
        switch self {
        case .original: "text.alignleft"
        case .identifier: "number"
        case .number: "123.rectangle"
        case .money: "dollarsign.circle"
        case .percent, .fraction: "percent"
        case .date: "calendar"
        case .phone: "phone"
        case .status: "circle.fill"
        }
    }

    public func render(_ raw: String) -> String {
        guard !raw.isEmpty, raw.utf8.count < 128 else { return raw }
        switch self {
        case .original, .identifier, .status: return raw
        case .date: return Self.date(raw) ?? raw
        case .phone: return Self.phone(raw) ?? raw
        default:
            guard let amount = Amount(raw) else { return raw }
            return amount.render(as: self) ?? raw
        }
    }

    private static let months = ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"]
    static func date(_ raw: String) -> String? {
        guard raw.utf8.count == 10 else { return nil }
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let y = Int(parts[0]), y > 0, let m = Int(parts[1]), (1...12).contains(m),
              let d = Int(parts[2]), d > 0 else { return nil }
        let leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
        guard d <= [31,leap ? 29 : 28,31,30,31,30,31,31,30,31,30,31][m-1] else { return nil }
        return "\(months[m-1]) \(d), \(parts[0])"
    }

    static func phone(_ raw: String) -> String? {
        guard raw.utf8.count <= 24, raw.utf8.allSatisfy({ (48...57).contains($0) || [32,40,41,43,45,46].contains($0) }) else { return nil }
        var digits = raw.filter(\.isNumber)
        let country = digits.count == 11 && digits.first == "1"
        if country { digits.removeFirst() }
        guard digits.count == 10, digits.first != "0", digits.first != "1", !raw.contains("+") || (country && raw.hasPrefix("+1")) else { return nil }
        return (country ? "+1 " : "") + "(\(digits.prefix(3))) \(digits.dropFirst(3).prefix(3))-\(digits.suffix(4))"
    }
}

// Never round or pass identifiers through floating point. Unrecognized syntax
// and outliers retain the original representation, even with a column override.
private struct Amount {
    let sign: String
    let currency: String
    let integer: String
    let decimal: String
    let percent: Bool
    let padded: Bool

    init?(_ raw: String) {
        guard raw.utf8.count < 96, !raw.isEmpty else { return nil }
        var s = raw[...]
        var prefix = ""
        if s.first == "(" && s.last == ")" {
            s = s.dropFirst().dropLast()
            prefix = "-"
        } else if s.first == "-" || s.first == "+" {
            prefix = String(s.removeFirst())
        }
        if let first = s.first, "$€£¥".contains(first) {
            currency = String(s.removeFirst())
            if prefix.isEmpty && s.first == "-" { prefix = String(s.removeFirst()) }
        } else { currency = "" }
        sign = prefix
        percent = s.last == "%"
        if percent { s = s.dropLast() }
        guard currency.isEmpty || !percent else { return nil }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, !parts[0].isEmpty else { return nil }
        let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
        if groups.count > 1 && (groups[0].count > 3 || !groups.dropFirst().allSatisfy({ $0.count == 3 })) { return nil }
        guard groups.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        integer = groups.joined()
        decimal = parts.count > 1 ? String(parts[1]) : ""
        guard parts.count == 1 || (!decimal.isEmpty && decimal.utf8.allSatisfy({ (48...57).contains($0) })) else { return nil }
        padded = integer.count > 1 && integer.first == "0"
    }

    func render(as kind: DisplayStyle) -> String? {
        guard !padded else { return nil }
        var whole = integer, fraction = decimal
        var symbol = currency, suffix = percent ? "%" : ""
        switch kind {
        case .money:
            guard !percent else { return nil }
            if symbol.isEmpty { symbol = "$" }
            if symbol != "¥" { while fraction.count < 2 { fraction += "0" } }
        case .percent, .fraction:
            guard currency.isEmpty else { return nil }
            suffix = "%"
            if kind == .fraction && !percent {
                whole += (fraction + "00").prefix(2)
                while whole.count > 1 && whole.first == "0" { whole.removeFirst() }
                fraction = String(fraction.dropFirst(2))
            }
        case .number: break
        default: return nil
        }
        var grouped = ""
        for (i,c) in whole.enumerated() {
            if i > 0 && (whole.count - i).isMultiple(of: 3) { grouped += "," }
            grouped.append(c)
        }
        return sign + symbol + grouped + (fraction.isEmpty ? "" : "." + fraction) + suffix
    }
}

public struct Prediction: Sendable {
    public let style: DisplayStyle
    public let reason: String
    public let sampleCount: Int

    public static func infer(heading: String, values: [String]) -> Prediction {
        let sample = values.prefix(128).filter { !$0.isEmpty }
        let terms = Set(heading.lowercased().split { !$0.isLetter }.map(String.init))
        func suggest(_ style: DisplayStyle, _ reason: String) -> Prediction {
            Prediction(style: style, reason: reason, sampleCount: sample.count)
        }
        guard !sample.isEmpty else { return suggest(.original, "No nonempty values in the sample.") }
        if !terms.isDisjoint(with: ["id","identifier","uuid","code","zip","zipcode","postal","postcode","sku","ssn","year","precinct","fips","serial","account","routing","barcode","pin","isbn","district"]) {
            return suggest(.identifier, "The heading indicates a code or identifier. All digits and leading zeros stay intact.")
        }
        if !terms.isDisjoint(with: ["phone","tel","telephone","mobile","cell","fax"]) && sample.allSatisfy({ DisplayStyle.phone($0) != nil }) {
            return suggest(.phone, "The heading and values match North American phone numbers.")
        }
        if sample.allSatisfy({ DisplayStyle.date($0) != nil }) {
            return suggest(.date, "Every sampled value is a valid year-month-day date.")
        }
        let amounts = sample.compactMap(Amount.init)
        if amounts.count == sample.count {
            if amounts.contains(where: { $0.padded || ($0.integer.count >= 10 && $0.decimal.isEmpty && $0.currency.isEmpty && !$0.percent) }) {
                return suggest(.identifier, "Leading zeros or long digit strings suggest identifiers.")
            }
            if amounts.allSatisfy(\.percent) {
                return suggest(.percent, "Every sampled value includes a percent sign. The scale stays unchanged.")
            }
            if amounts.allSatisfy({ !$0.currency.isEmpty }) || (terms.contains("usd") && amounts.allSatisfy({ !$0.percent })) {
                return suggest(.money, "Currency symbols or a USD heading identify monetary amounts.")
            }
            if amounts.allSatisfy({ $0.currency.isEmpty && !$0.percent }) {
                return suggest(.number, "Every sampled value is numeric. Group thousands and keep the original precision.")
            }
        }
        let states: Set<String> = ["pending","in progress","in transit","complete","completed","approved","passed","paid","refunded","sent","rejected","failed","error","cancelled","canceled","active","inactive","yes","no","true","false","open","closed","delivered","unpaid","draft","overdue","processing","shipped","on hold"]
        if sample.allSatisfy({ $0.utf8.count <= 32 }) &&
            (sample.allSatisfy({ states.contains($0.lowercased()) }) ||
             (terms.contains("status") && Set(sample).count <= 16)) {
            return suggest(.status, "Short status labels can be distinguished by their text and color.")
        }
        if !terms.isDisjoint(with: ["date","dob"]) {
            return suggest(.original, "Dates are mixed or ambiguous. Keeping the original avoids swapping month and day.")
        }
        return suggest(.original, "Keep the original spelling and punctuation for text or mixed values.")
    }
}

func numericValue(_ string: String) -> Decimal? {
    guard let amount = Amount(string), amount.integer.count + amount.decimal.count <= 38 else { return nil }
    let text = amount.sign + amount.integer + (amount.decimal.isEmpty ? "" : "." + amount.decimal)
    return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
}
