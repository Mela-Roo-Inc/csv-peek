import Foundation
import Testing
@testable import PeekCore

private func withSource<T>(_ input: Data, run: (Source) async throws -> T) async throws -> T {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
    try input.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await run(Source(url))
}
private func indexed(_ source: Source, options: Options = Options(), step: Int = 3) async throws -> RowIndex {
    let format = try Format.inspect(source, options: options)
    var index = RowIndex(format: format)
    try await RowIndex.build(source: source, format: format, blockSize: step) { index.append($0) }
    return index
}

@Test func everyBoundary() async throws {
    let text = "\u{feff}Name,ZIP,Notes\r\nAna,00123,\"First, line\r\nNext\"\"!\"\r\nBo,,\"\"\rC,03,End\n,4,"
    try await withSource(Data(text.utf8)) { source in
        for step in 1...24 {
            let index = try await indexed(source, step: step)
            #expect(index.count == 4 && index.columns == 3)
            #expect(index.format.header && !index.unclosed)
            var reader = Reader(source)
            #expect(try reader.fields(0, in: index) == ["Ana", "00123", "First, line\r\nNext\"!"])
            #expect(try reader.fields(1, in: index) == ["Bo","",""])
            #expect(try reader.fields(2, in: index) == ["C","03","End"])
            #expect(try reader.fields(3, in: index) == ["","4",""])
            #expect(try reader.matching("aNa", in: index) == [0])
            #expect(try reader.matching("Next\"!", in: index) == [0])
        }
    }
}

@Test func formatting() async throws {
    for (separator, delimiter) in [("\t", Delimiter.tab), (";", .semicolon), ("|", .pipe), (",", .comma)] {
        let text = "ID\(separator)Place\r\n0002\(separator)\"München, DE\"\n0003\(separator)東京\n"
        for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian] {
            let bom: [UInt8] = encoding == .utf8 ? [] : (encoding == .utf16LittleEndian ? [255,254] : [254,255])
            let data = try #require(text.data(using: encoding))
            try await withSource(Data(bom) + data) { source in
                let index = try await indexed(source)
                #expect(index.format.delimiter == delimiter)
                #expect(index.heading(at: 1) == "Place")
                #expect(index.count == 2)
                var reader = Reader(source)
                #expect(try reader.fields(0, in: index) == ["0002","München, DE"])
                #expect(try reader.matching("mÜNCHEN", in: index) == [0])
                #expect(try reader.fields(1, in: index) == ["0003","東京"])
            }
        }
    }
}
@Test func windowsAndDirective() async throws {
    let text = "sep=;\r\nName;Cost\nFrançois;€5,20"
    let data = try #require(text.data(using: .windowsCP1252))
    try await withSource(data) { source in
        let index = try await indexed(source)
        var reader = Reader(source)
        #expect(index.format.encoding == .windows && index.format.delimiter == .semicolon)
        #expect(try reader.fields(0, in: index) == ["François", "€5,20"])
    }
}
@Test func headerAndOverrides() async throws {
    try await withSource(Data("0001,2026-10-02\n0021,2026-11-04\n".utf8)) { source in
        let index = try await indexed(source)
        #expect(index.count == 2 && !index.format.header)
        #expect(index.heading(at: 0) == "Column 1")
        var options = Options()
        options.header = true
        options.delimiter = .pipe
        let changed = try await indexed(source, options: options)
        #expect(changed.count == 1 && changed.columns == 1)
    }
}
@Test func emptyAndIrregular() async throws {
    for input in ["", "\u{feff}"] {
        try await withSource(Data(input.utf8)) { source in
            let index = try await indexed(source)
            #expect(index.count == 0 && index.final)
        }
    }
    try await withSource(Data("ID,Name\n1,Smith\n2,Lee,B\n3\n4,\"unclosed".utf8)) { source in
        let index = try await indexed(source)
        var reader = Reader(source)
        #expect(index.count == 4 && index.columns == 3 && index.unclosed)
        #expect(try reader.fields(1, in: index) == ["2","Lee","B"])
        #expect(try reader.fields(2, in: index) == ["3"])
    }
}
@Test func longLineAndRandomReads() async throws {
    let long = String(repeating: "🌱", count: 75000)
    try await withSource(Data("Name,Notes\nFirst,\"\(long)\"\nLast,done".utf8)) { source in
        let index = try await indexed(source, step: 16384)
        var reader = Reader(source)
        #expect(try reader.fields(1, in: index) == ["Last","done"])
        #expect(try reader.fields(0, in: index) == ["First",long])
    }
}
@Test func changedFile() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data("1,2\n3,4".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try Source(url)
    let index = try await indexed(source)
    try Data("1".utf8).write(to: url)
    var reader = Reader(source)
    #expect(throws: FileProblem.self) { try reader.fields(1, in: index) }
}
@Test func throughput() async throws {
    guard let path = ProcessInfo.processInfo.environment["PEEK_BENCH"] else { return }
    let start = ContinuousClock.now
    let source = try Source(URL(fileURLWithPath: path))
    let format = try Format.inspect(source)
    var index = RowIndex(format: format)
    var first: Duration?
    try await RowIndex.build(source: source, format: format) { batch in
        index.append(batch)
        if first == nil && index.count > 0 { first = start.duration(to: .now) }
    }
    let done = ContinuousClock.now
    var reader = Reader(source)
    let last = try reader.fields(index.count - 1, in: index)
    #expect(index.count == 1_000_000 && last.first == "01000000")
    let matches = try reader.matching("West Bank", in: index)
    #expect(matches.count == 250_000)
    let filtered = ContinuousClock.now
    let places = try reader.columnValues(2, plan: Query(), search: "", changes: [:], in: index)
    #expect(places.count == 4 && places.allSatisfy { $0.count == 250_000 })
    print("Bytes", source.size, "rows", index.count, "first block", first as Any, "indexed", start.duration(to: done), "filter", done.duration(to: filtered), "column choices", filtered.duration(to: .now))
}

@Test func smartFormats() {
    #expect(Prediction.infer(heading: "Voter ID", values: ["123456789","0021"]).style == .identifier)
    #expect(Prediction.infer(heading: "ZIP", values: ["90210"]).style == .identifier)
    #expect(Prediction.infer(heading: "date", values: ["03/04/2026"]).style == .original)
    #expect(Prediction.infer(heading: "price", values: ["$32.1","$1,245.00"]).style == .money)
    #expect(Prediction.infer(heading: "score", values: ["1000.001","-10",""]).style == .number)
    #expect(Prediction.infer(heading: "amount", values: ["42","N/A"]).style == .original)
    #expect(Prediction.infer(heading: "Mobile", values: ["5045550123"]).style == .phone)
    #expect(Prediction.infer(heading: "Status", values: ["Pending","Complete"]).style == .status)
    #expect(DisplayStyle.phone.render("5045550123") == "(504) 555-0123")
    #expect(DisplayStyle.date.render("2024-02-29") == "Feb 29, 2024")
    #expect(DisplayStyle.date.render("2026-02-29") == "2026-02-29")
    #expect(DisplayStyle.money.render("1000") == "$1,000.00")
    #expect(DisplayStyle.money.render("-€1234.123") == "-€1,234.123")
    #expect(DisplayStyle.money.render("($1,048.0)") == "-$1,048.00")
    #expect(DisplayStyle.number.render("12345678901234567890.00") == "12,345,678,901,234,567,890.00")
    #expect(DisplayStyle.number.render("0000000000001") == "0000000000001")
    #expect(DisplayStyle.number.render("1,23") == "1,23")
    #expect(DisplayStyle.fraction.render("0.02345") == "2.345%")
    #expect(DisplayStyle.percent.render("25") == "25%")
    #expect(DisplayStyle.percent.render("0.25%") == "0.25%")
    #expect(DisplayStyle.fraction.render("25%") == "25%")
}

@Test func sortFilterGroupWithChanges() async throws {
    let content = Data("Name,Total,Status\nAnn,100,Paid\nBob,20,Open\nCam,2,Paid\nDan,20,Open".utf8)
    try await withSource(content) { source in
        let index = try await indexed(source)
        var reader = Reader(source)
        var plan = Query()
        plan.sort = 1
        plan.numeric = true
        let sorted = try reader.query(plan, search: "", changes: [:], in: index)
        #expect(sorted.order == [2,1,3,0])
        plan.group = 2
        plan.descending = true
        let grouped = try reader.query(plan, search: "", changes: [0:[1:"1"]], in: index)
        #expect(grouped.order == [1,3,2,0])
        #expect(grouped.displayed(collapsed: [0]) == [-1,-2,2,0])
        plan.conditions[1] = Condition(.above, "5")
        plan.conditions[2] = Condition(.equals, "paid")
        let edited = try reader.query(plan, search: "Kat", changes: [0:[0:"Kate"]], in: index)
        #expect(edited.order == [0])
    }
}

@Test func atomicSaveAndExport() async throws {
    for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian, .windowsCP1252] {
        let sourceURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        let export = sourceURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: sourceURL); try? FileManager.default.removeItem(at: export) }
        let prefix: [UInt8] = encoding == .utf16LittleEndian ? [255,254] : (encoding == .utf16BigEndian ? [254,255] : (encoding == .utf8 ? [239,187,191] : []))
        let content = "sep=;\r\nName;Notes;ZIP\r\n\"François\";\"in; store\";00014\r\nBo;hi;01011\r\nC;last;00001"
        let data = try #require(content.data(using: encoding))
        try (Data(prefix) + data).write(to: sourceURL)
        let source = try Source(sourceURL)
        let index = try await indexed(source)
        let edits = [0: [1:"say \"yes\";\nthen go"]]
        try source.save(index, changes: edits, to: export, order: [2,0])
        let exported = try Source(export)
        let exportedIndex = try await indexed(exported)
        #expect(exportedIndex.count == 2)
        var reader = Reader(exported)
        #expect(try reader.fields(0, in: exportedIndex) == ["C","last","00001"])
        #expect(try reader.fields(1, in: exportedIndex) == ["François","say \"yes\";\nthen go","00014"])
        try source.save(index, changes: edits, to: sourceURL)
        let expected = content.replacingOccurrences(of: "\"in; store\"", with: "\"say \"\"yes\"\";\nthen go\"")
        let expectedBytes = try #require(expected.data(using: encoding))
        #expect(try Data(contentsOf: sourceURL) == Data(prefix) + expectedBytes)
        #expect(throws: (any Error).self) { try source.save(index, changes: [:], to: sourceURL) }
    }
}
@Test func preventOverwrite() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let data = try #require("Name,ID\nFrançois,0003".data(using: .windowsCP1252))
    try data.write(to: url)
    let source = try Source(url)
    let index = try await indexed(source)
    #expect(throws: SaveProblem.self) { try source.save(index, changes: [0:[0:"🌱"]], to: url) }
    #expect(throws: SaveProblem.self) { try source.save(index, changes: [:], to: url, order: []) }
    #expect(try Data(contentsOf: url) == data)
    try Data("changed".utf8).write(to: url, options: .atomic)
    #expect(throws: SaveProblem.self) { try source.save(index, changes: [0:[0:"New"]], to: url) }
    #expect(try Data(contentsOf: url) == Data("changed".utf8))
}

@Test func headerSortTogglesAndKeepsTheView() async throws {
    let input = Data("Name,Units,Team\nZoe,2,A\nBen,10,A\nAmy,8,B\nMax,3,B\nJoe,1,C".utf8)
    try await withSource(input) { source in
        let index = try await indexed(source)
        var reader = Reader(source)
        var plan = Query()
        plan.group = 2
        plan.conditions[1] = Condition(.above, "1")
        plan.sortBy(1, numeric: true)
        #expect(plan.descending == false)
        let ascending = try reader.query(plan, search: "", changes: [:], in: index)
        #expect(ascending.order == [0,1,3,2])
        plan.sortBy(1, numeric: true)
        let descending = try reader.query(plan, search: "", changes: [:], in: index)
        #expect(descending.order == [1,0,2,3])
        plan.sortBy(1, numeric: true, descending: true)
        #expect(plan.descending)
        plan.sortBy(0, numeric: false)
        #expect(!plan.descending && !plan.numeric && plan.group == 2 && plan.conditions.count == 1)
        let byName = try reader.query(plan, search: "", changes: [:], in: index)
        #expect(byName.order == [1,0,2,3])
        plan.sortBy(0, numeric: false)
        plan.sortBy(0, numeric: false)
        #expect(!plan.descending)
    }
}

@Test func columnValueFiltersCombineWithSearchAndOtherColumns() async throws {
    let input = Data("Name,Status,Region\nAna,Open,East\nBen,Closed,East\nCara,Open,West\nDana,Open,East\nEli,,East\nFinn,open,East\nGus,Pending,West".utf8)
    try await withSource(input) { source in
        let index = try await indexed(source)
        var reader = Reader(source)
        var plan = Query()
        plan.conditions[1] = .oneOf(["Open","Closed","Pending"])
        plan.conditions[2] = Condition(.equals, "East")
        let values = try reader.columnValues(1, plan: plan, search: "", changes: [:], in: index)
        #expect(values.map(\.text) == ["","Closed","Open","Pending","open"])
        #expect(values.map(\.count) == [1,1,2,0,1])
        #expect(try ColumnValue.matching("OP", in: values).map(\.text) == ["Open","open"])
        let result = try reader.query(plan, search: "", changes: [:], in: index)
        #expect(result.order == [0,1,3])
        let changed = [4:[1:"Open"]]
        let edited = try reader.columnValues(1, plan: plan, search: "east", changes: changed, in: index)
        #expect(edited.first(where: { $0.text == "Open" })?.count == 3)
        let narrowed = try reader.query(plan, search: "Eli", changes: changed, in: index)
        #expect(narrowed.order == [4])
        plan.conditions[1] = .oneOf(["", "open"])
        let blanks = try reader.query(plan, search: "", changes: [:], in: index)
        #expect(blanks.order == [4,5])
    }
}

@Test func bufferedAndStreamingQueriesAgree() async throws {
    let csv = "ID,Customer,Status,Amount\r\n1,\"O\"\"Neil, Ana\",Paid,10\r\n2,李,Paid,2\r\n3,\"Line\nTwo\",Open,3"
    for encoding in [String.Encoding.utf8, .utf16] {
        try await withSource(try #require(csv.data(using: encoding))) { source in
            let index = try await indexed(source, step: 7)
            var reader = Reader(source)
            var plan = Query()
            plan.sortBy(3, numeric: true)
            plan.group = 2
            plan.conditions[2] = .oneOf(["Paid", "Open"])
            for search in ["", "ana", "李", "O\"Neil", "Line\nTwo", "Paid", "absent"] {
                let normal = try reader.query(plan, search: search, changes: [:], in: index)
                let instant = try #require(try reader.bufferedQuery(plan, search: search, in: index))
                #expect(instant.order == normal.order)
                #expect(instant.displayed(collapsed: [0]) == normal.displayed(collapsed: [0]))
            }
        }
    }
}

@Test func viewportReadsBothDirectionsAndLargeFields() async throws {
    let huge = String(repeating: "🙂", count: 10000)
    let values = (0..<1600).map { $0 == 888 ? huge : "Item \($0) – 東京" }
    let csv = "ID,Name\n" + values.enumerated().map { "\($0),\($1)" }.joined(separator: "\n")
    try await withSource(Data(csv.utf8)) { source in
        let index = try await indexed(source, step: 4096)
        var reader = Reader(source, viewport: true)
        #expect(try reader.bufferedQuery(Query(), search: "", in: index) == nil)
        for i in [1599, 1598, 888, 887, 889, 0] + Array(stride(from: 1599, through: 0, by: -17)) {
            #expect(try reader.fields(i, in: index) == ["\(i)", values[i]])
        }
    }
}

@Test func singleColumnOrdersMatchFullRows() async throws {
    // Cross the sample boundary so the scan has to parse quoted values,
    // missing fields and non-ASCII text directly from the file.
    let values = ["2", "10", "2.0", "-3", "x", "X", "", "$2", "(1.50)", "Å", "å", "0001", "2%", "+3"]
    var rows = ["ID\tNotes\tValue\tTail"]
    for i in 0..<260 {
        let prefix = "\(i)\t\"Part\t\(i % 2)\n\"\"Q\"\"\""
        rows.append(i % 17 == 0 ? prefix : prefix + "\t\(values[i % values.count])\t\(i % 2 == 0 ? "Yes" : "No")")
    }
    let content = rows.joined(separator: "\r\n")
    for encoding in [String.Encoding.utf8, .utf16] {
        let bytes = try #require(content.data(using: encoding))
        try await withSource(bytes) { source in
            let index = try await indexed(source, step: 1024)
            try #require(index.count == 260)
            var reader = Reader(source)
            for row in [0, 129, 136, 259] {
                let fields = try reader.fields(row, in: index)
                for column in 0...4 {
                    let value = try reader.field(column, row: row, in: index)
                    #expect(value == (fields.indices.contains(column) ? fields[column] : ""))
                }
            }
            let edits: Changes = [0: [2: "5.01", 3: "Yes"], 9: [2: "x"], 249: [2: ""]]
            for numeric in [true, false] {
                for filtered in [false, true] {
                    var plan = Query()
                    if filtered { plan.conditions[3] = .oneOf(["Yes"]) }
                    let search = filtered ? "Part" : ""
                    let orders = try reader.sortOrders(column: 2, numeric: numeric, conditions: plan.conditions,
                                                       search: search, changes: edits, in: index)
                    for descending in [true, false] {
                        plan.sortBy(2, numeric: numeric, descending: descending)
                        let reference = try reader.query(plan, search: search, changes: edits, in: index)
                        #expect(orders.rows(descending: descending).order == reference.order)
                    }
                }
            }
        }
    }
}

@Test func headingSearchScopesTerms() async throws {
    let text = "Record ID\tRegion\tCount\tNote\tCode\tcode\tX:Y\n" +
        "0012\tR03\t42\t09:00\tx\ty\tz\n0013\tR05\t12\tR03\ty\tx\ta\n0014\tR030\t80\tA=B:C\tx\ty\tz"
    try await withSource(Data(text.utf8)) { source in
        var options = Options()
        options.header = true
        let index = try await indexed(source, options: options)
        let catalog = HeadingSearch(index)
        #expect(catalog.suggestions("re").map(\.name) == ["Record ID", "Region"])
        #expect(catalog.suggestions("code").map(\.token) == ["#5", "#6"])
        #expect(catalog.suggestions("X:Y").first?.token == "#7")
        var reader = Reader(source)
        for (query, expected) in [("Record ID=0012", [0]), ("region:R03", [0,2]), ("Region = r03", [0]),
                                  ("Count>42", [2]), ("Count<42", [1]), ("Note=A=B:C", [2]),
                                  ("09:00", [0]), ("R03", [0,1,2]), ("#6=x",[1]), ("#7:z",[0,2])] {
            #expect(try reader.matching(query, in: index) == expected)
        }
        var plan = Query()
        plan.conditions[2] = Condition(.above, "60")
        #expect(try reader.query(plan, search: "Region:R03", changes: [:], in: index).order == [2])
        #expect(try reader.matching("Region=R03", in: index, changes: [1: [1: "R03"]]) == [0,1])
        let values = try reader.columnValues(2, plan: plan, search: "Region:R03", changes: [:], in: index)
        #expect(values.map(\.text) == ["42", "80"])
    }
}

@Test func numericBucketsMatchStableComparison() async throws {
    let amounts = ["-1.25","2","2.00","-0.5","", "+4", "5", "\"2\""]
    var text = "Name\tAmount\tCount\tMixed\tWide\r\n"
    for i in 0..<240 {
        let prefix = "\"A\tB\n" + String(repeating: "q", count: 4500) + "\""
        let mixed = i == 236 ? "unavailable" : "3"
        text += "\(prefix)\t\(amounts[i % amounts.count])\t\(i % 7)\t\(mixed)\t\(i * 90_000)\r\n"
    }
    try await withSource(Data(text.utf8)) { source in
        let index = try await indexed(source, step: 32_768)
        #expect(index.numeric[1] != nil && index.numeric[2] != nil)
        #expect(index.numeric[3] == nil && index.numeric[4] != nil)
        var reader = Reader(source)
        for column in 1...4 {
            for changed in [false, true] {
                let edits: Changes = changed ? [30: [column: "9.8"]] : [:]
                var plan = Query()
                if changed { plan.conditions[2] = .oneOf(["1", "2"]) }
                let orders = try reader.sortOrders(column: column, numeric: true, conditions: plan.conditions,
                                                   search: "", changes: edits, in: index)
                for down in [true,false] {
                    plan.sortBy(column, numeric: true, descending: down)
                    let reference = try reader.query(plan, search: "", changes: edits, in: index)
                    #expect(orders.rows(descending: down).order == reference.order)
                }
            }
        }
    }
}

@Test func sparseNumericOrders() throws {
    let source: [Int64] = [19_000_003, -22, 9, .max, -22, 9, .max]
    let index = try NumericIndex.sparseOrder(source)
    let orders = try index.orders(rows: nil)
    #expect(orders.ascending.order == [1, 4, 2, 5, 0, 3, 6])
    #expect(orders.descending.order == [0, 2, 5, 1, 4, 3, 6])
    let subset = try index.orders(rows: [2,3,4,5])
    #expect(subset.descending.order == [2,5,4,3])
}
