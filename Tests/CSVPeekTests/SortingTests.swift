import AppKit
import Testing
@testable import CSVPeek

extension GridTests {
    private func press(_ viewer: Viewer, position: Int, count: Int) throws {
        let header = try #require(viewer.grid.headerView as? ColumnHeaderView)
        let rect = header.headerRect(ofColumn: position)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        try #require(header.sortTarget(at: point) == position)
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: header.convert(point, to: nil),
            modifierFlags: [], timestamp: CACurrentMediaTime(), windowNumber: header.window?.windowNumber ?? 0,
            context: nil, eventNumber: count, clickCount: count, pressure: 1))
        header.mouseDown(with: event)
    }

    @Test func rapidSort() async throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        let rows = (0..<50).map { "Item \($0)\t\($0 % 10)\t\($0 % 2 == 0 ? "Even" : "Odd")" }
        try (["Product\tCount\tCategory"] + rows).joined(separator: "\r\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let owner = Application()
        let viewer = Viewer(appDelegate: owner)
        let window = try #require(viewer.window)
        defer { window.close() }
        viewer.open(url)
        await viewer.readTask?.value
        window.layoutIfNeeded()
        try #require(viewer.grid.numberOfRows == 50)
        let header = try #require(viewer.grid.headerView as? ColumnHeaderView)
        viewer.showFilters = true
        viewer.refreshFilterButtons()
        let rect = header.headerRect(ofColumn: 2)
        #expect(header.sortTarget(at: NSPoint(x: rect.maxX - 1, y: rect.midY)) == nil)
        #expect(header.sortTarget(at: NSPoint(x: rect.maxX - 15, y: rect.midY)) == nil)
        for count in 1...50 {
            try press(viewer, position: 2, count: count)
            let reversed = count.isMultiple(of: 2)
            #expect(viewer.plan.descending == reversed)
            #expect(viewer.matches?.first == (reversed ? 9 : 0))
            #expect(viewer.matches?[1] == (reversed ? 19 : 10))
            #expect(viewer.filterTask == nil)
        }
        try press(viewer, position: 3, count: 1)
        #expect(viewer.grid.tableColumns[2].title == "Count")
        #expect(viewer.grid.tableColumns[3].title == "↑ Category")
        viewer.search.stringValue = "Odd"
        viewer.updateFilter()
        try press(viewer, position: 2, count: 1)
        #expect(viewer.matches?.count == 25)
        #expect(viewer.matches?.first == 1)
        viewer.search.stringValue = "Category=Odd sort:-Count"
        viewer.updateFilter()
        viewer.finishSearch()
        #expect(viewer.search.stringValue == "Category=Odd")
        #expect(viewer.plan.descending)
        #expect(viewer.matches?.count == 25)
        #expect(viewer.matches?.first == 9)
        let item = try #require(viewer.headingSearch?.suggestions("cate").first)
        viewer.chooseHeading(item, action: .equals)
        #expect(viewer.search.stringValue == "Category=")
        #expect(viewer.matches?.count == 50)
        viewer.search.stringValue = "Category:dd"
        viewer.updateFilter()
        viewer.sortColumn(2, descending: false)
        #expect(viewer.matches?.count == 25)
        viewer.changes[1] = [1: "42"]
        viewer.updateFilter()
        await viewer.filterTask?.value
        try press(viewer, position: 2, count: 2)
        #expect(viewer.matches?.first == 1)
        viewer.resetView()
        #expect(viewer.matches == nil)
    }

    @Test func contextMenuIcons() async throws {
        _ = NSApplication.shared
        let owner = Application()
        let viewer = Viewer(appDelegate: owner)
        let window = try #require(viewer.window)
        defer { window.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        try "Item,Units\nTea,5\nJuice,3\nCoffee,1\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        viewer.open(url)
        await viewer.readTask?.value
        window.layoutIfNeeded()
        let grid = viewer.grid
        let cell = grid.frameOfCell(atColumn: 2, row: 0)
        let hit = grid.convert(NSPoint(x: cell.midX, y: cell.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: hit, modifierFlags: [],
            timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
        let cells = try #require(grid.menu(for: click))
        #expect(cells.items.count == 5)
        #expect(cells.items.allSatisfy { $0.image != nil && $0.target != nil && !$0.title.isEmpty })
        #expect(cells.item(withTitle: "Copy Cell")?.target === grid)
        let columns = try #require(viewer.columnMenu(2))
        let commands = columns.items.filter { $0.action != nil }
        #expect(commands.count == 6)
        #expect(commands.allSatisfy { $0.image != nil && $0.target === viewer && !$0.title.isEmpty })
        let ascending = try #require(columns.item(withTag: 1))
        columns.performActionForItem(at: columns.index(of: ascending))
        await viewer.filterTask?.value
        let sorted = try #require(viewer.columnMenu(2))
        #expect(sorted.item(withTag: 1)?.state == .on)
        #expect(sorted.item(withTag: 3)?.image != nil)
    }

    @Test func sparseNumericSort() async throws {
        guard let path = ProcessInfo.processInfo.environment["PEEK_SPARSE_TSV"] else { return }
        _ = NSApplication.shared
        let owner = Application()
        let viewer = Viewer(appDelegate: owner)
        let window = try #require(viewer.window)
        defer { window.close() }
        let opened = CACurrentMediaTime()
        viewer.open(URL(fileURLWithPath: path))
        await viewer.readTask?.value
        window.layoutIfNeeded()
        let grid = viewer.grid
        let canvas = try #require(grid.canvas)
        try #require(grid.numberOfRows == 3_900_000)
        print("Wide numeric open through index ms", (CACurrentMediaTime() - opened) * 1000)
        for i in 0..<4 {
            viewer.resetView()
            canvas.resetRows()
            let start = CACurrentMediaTime()
            try press(viewer, position: 2, count: 1)
            await viewer.filterTask?.value
            window.layoutIfNeeded()
            while !canvas.prepare(grid.convert(canvas.bounds, from: canvas), viewer: viewer) {
                try #require(CACurrentMediaTime() - start < 5)
                try await Task.sleep(for: .microseconds(100))
            }
            let elapsed = (CACurrentMediaTime() - start) * 1000
            let first = try #require(viewer.matches?.first)
            let last = try #require(viewer.matches?.last)
            #expect(viewer.fieldsForRow(first)[1] == "0")
            #expect(viewer.fieldsForRow(last)[1] == "3899999")
            print("Wide numeric through page ms", i, elapsed)
        }
    }

    // Tools/sample.py with 1,000,000 orders. Each interval includes one 2x offscreen frame.
    @Test func millionCSV() async throws {
        guard let path = ProcessInfo.processInfo.environment["PEEK_MILLION_CSV"] else { return }
        _ = NSApplication.shared
        let owner = Application()
        let viewer = Viewer(appDelegate: owner)
        let window = try #require(viewer.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1160, height: 720))
        let grid = viewer.grid
        let canvas = try #require(grid.canvas)
        let pipeline = try #require(GridPipeline.shared)
        let renderer = GridRenderer(pipeline: pipeline)
        let opened = CACurrentMediaTime()
        viewer.open(URL(fileURLWithPath: path))
        await viewer.readTask?.value
        window.layoutIfNeeded()
        let viewport = grid.convert(canvas.bounds, from: canvas)
        try #require(!viewport.isEmpty)
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: Int(viewport.width * 2), height: Int(viewport.height * 2), mipmapped: false)
        spec.usage = .renderTarget
        spec.storageMode = .private
        let target = try #require(pipeline.device.makeTexture(descriptor: spec))
        func drawFrame() throws {
            let command = try #require(try renderer.draw(viewer: viewer, viewport: viewport,
                scale: 2, target: target, page: canvas.page))
            command.waitUntilCompleted()
            try #require(command.status == .completed)
        }
        func elapsed(_ start: CFTimeInterval) async throws -> Double {
            await viewer.filterTask?.value
            window.layoutIfNeeded()
            while !canvas.prepare(viewport, viewer: viewer) {
                try #require(CACurrentMediaTime() - start < 10)
                try await Task.sleep(for: .microseconds(100))
            }
            try drawFrame()
            let ms = (CACurrentMediaTime() - start) * 1000
            try #require(viewer.problem == nil)
            return ms
        }
        let openMS = try await elapsed(opened)
        try #require(grid.numberOfRows == 1_000_000)
        try #require(viewer.index?.columns == 9)
        try #require(viewer.index?.format.delimiter == .comma)
        let sortStart = CACurrentMediaTime()
        try press(viewer, position: 5, count: 1)
        let sortMS = try await elapsed(sortStart)
        try #require(viewer.matches?.count == 1_000_000)
        let lowest = try #require(viewer.matches?.first)
        try #require(viewer.fieldsForRow(lowest)[4] == "1")
        let reverseStart = CACurrentMediaTime()
        try press(viewer, position: 5, count: 2)
        let reverseMS = try await elapsed(reverseStart)
        let highest = try #require(viewer.matches?.first)
        try #require(viewer.fieldsForRow(highest)[4] == "57")
        viewer.resetView()
        viewer.search.stringValue = "Location=West Bank"
        let filterStart = CACurrentMediaTime()
        viewer.updateFilter()
        let filterMS = try await elapsed(filterStart)
        try #require(viewer.matches?.count == 250_000)
        try #require(viewer.matches?.allSatisfy { $0 % 4 == 3 } == true)
        print("Million CSV ms", openMS, sortMS, reverseMS, filterMS)
    }

    // Generate the fixture with Tools/large_sample.py. No user documents needed.
    @Test func largeTSVSort() async throws {
        guard let path = ProcessInfo.processInfo.environment["PEEK_LARGE_TSV"] else { return }
        _ = NSApplication.shared
        let owner = Application()
        let viewer = Viewer(appDelegate: owner)
        let window = try #require(viewer.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1160, height: 720))
        let opened = CACurrentMediaTime()
        viewer.open(URL(fileURLWithPath: path))
        await viewer.readTask?.value
        window.layoutIfNeeded()
        let grid = viewer.grid
        let canvas = try #require(grid.canvas)
        var viewport: NSRect { grid.convert(canvas.bounds, from: canvas) }
        try #require(viewer.problem == nil)
        try #require(grid.numberOfRows == 3_900_000)
        try #require(viewer.index?.columns == 34)
        try #require(viewer.index?.format.delimiter == .tab)
        try #require(!viewport.isEmpty)
        print("TSV open through index and layout ms", (CACurrentMediaTime() - opened) * 1000)
        func prepare() async throws {
            let clock = ContinuousClock.now
            while !canvas.prepare(viewport, viewer: viewer) {
                try #require(clock.duration(to: .now) < .seconds(5))
                try await Task.sleep(for: .microseconds(100))
            }
        }
        let pipeline = try #require(GridPipeline.shared)
        let renderer = GridRenderer(pipeline: pipeline)
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(viewport.width * 2),
                                                            height: Int(viewport.height * 2), mipmapped: false)
        spec.usage = .renderTarget
        spec.storageMode = .private
        let target = try #require(pipeline.device.makeTexture(descriptor: spec))
        // Keep synchronous GPU timing inside this test, just like benchmarkScroll.
        func renderFrame() throws {
            let command = try #require(try renderer.draw(viewer: viewer, viewport: viewport,
                scale: 2, target: target, page: canvas.page))
            command.waitUntilCompleted()
            #expect(command.status == .completed)
        }
        var fresh = [Double]()
        for i in 0..<12 {
            viewer.resetView()
            canvas.resetRows()
            let start = CACurrentMediaTime()
            try press(viewer, position: 3, count: 1)
            await viewer.filterTask?.value
            try await prepare()
            window.layoutIfNeeded()
            try renderFrame()
            fresh.append((CACurrentMediaTime() - start) * 1000)
            let row = try #require(viewer.matches?.first)
            #expect(viewer.fieldsForRow(row)[2] == "0")
            print("Uncached Count through GPU", i, fresh.last!, "ms")
        }
        print("Uncached Count median ms",(fresh.sorted()[5] + fresh.sorted()[6]) / 2,"max",fresh.max()!)
        viewer.resetView()
        for (column, low, high) in [(1, "000000000", "003899999"), (3, "0", "99999"), (34, "Closed", "Open")] {
            grid.scrollColumnToVisible(column)
            window.layoutIfNeeded()
            let start = CACurrentMediaTime()
            try press(viewer, position: column, count: 1)
            let token = viewer.filterRevision
            try #require(viewer.filterTask != nil)
            try press(viewer, position: column, count: 2)
            #expect(viewer.filterRevision == token)
            await viewer.filterTask?.value
            try await prepare()
            let ms = (CACurrentMediaTime() - start) * 1000
            try #require(viewer.matches?.count == 3_900_000)
            let last = try #require(viewer.matches?.first)
            #expect(viewer.fieldsForRow(last)[column - 1] == high)
            try press(viewer, position: column, count: 3)
            try await prepare()
            let first = try #require(viewer.matches?.first)
            #expect(viewer.fieldsForRow(first)[column - 1] == low)
            var times = [Double]()
            var frames = [Double]()
            var misses = 0
            for count in 4..<104 {
                let t = CACurrentMediaTime()
                try press(viewer, position: column, count: count)
                window.layoutIfNeeded()
                let ready = canvas.prepare(viewport, viewer: viewer)
                times.append((CACurrentMediaTime() - t) * 1000)
                if !ready { misses += 1; try await prepare() }
                try renderFrame()
                frames.append((CACurrentMediaTime() - t) * 1000)
                #expect(viewer.filterTask == nil)
                #expect(viewer.matches?.first == (count.isMultiple(of: 2) ? last : first))
            }
            print("TSV column",column,"initial ms",ms,"100 warm presses ms median",times.sorted()[50],
                  "p95",times.sorted()[94],"page misses",misses)
            print("TSV through GPU completion median ms",frames.sorted()[50],"p95",frames.sorted()[94])
            #expect(misses == 0)
        }
        viewer.resetView()
        viewer.search.stringValue = "Region=R03"
        let scopedStart = CACurrentMediaTime()
        viewer.updateFilter()
        await viewer.filterTask?.value
        try await prepare()
        print("Named filter ms", (CACurrentMediaTime() - scopedStart) * 1000)
        try #require(viewer.matches?.count == 60_938)
        let filteredStart = CACurrentMediaTime()
        try press(viewer, position: 3, count: 1)
        await viewer.filterTask?.value
        try await prepare()
        try renderFrame()
        print("Named filter then numeric sort through GPU ms", (CACurrentMediaTime() - filteredStart) * 1000)
        #expect(viewer.matches?.count == 60_938)
        #expect(viewer.matches?.allSatisfy { $0 % 64 == 3 } == true)
        viewer.resetView()
        let filterStart = CACurrentMediaTime()
        viewer.plan.conditions[1] = .oneOf(["R03", "R05"])
        viewer.updateFilter()
        await viewer.filterTask?.value
        try await prepare()
        print("TSV two-value filter through page ms", (CACurrentMediaTime() - filterStart) * 1000)
        #expect(viewer.matches?.count == 121_876)
        #expect(viewer.matches?.first == 3)
        try press(viewer, position: 1, count: 1)
        viewer.resetView()
        #expect(viewer.filterTask == nil)
        #expect(viewer.matches == nil)
    }
}
