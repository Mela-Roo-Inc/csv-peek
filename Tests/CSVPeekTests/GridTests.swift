import AppKit
import Testing
@testable import CSVPeek

@MainActor private func until(_ done: () -> Bool) async throws {
    let start = ContinuousClock.now
    while !done() {
        if start.duration(to: .now) > .seconds(5) { throw CocoaError(.fileReadUnknown) }
        try await Task.sleep(for: .microseconds(100))
    }
}

@MainActor private func descendants(_ view: NSView) -> Int {
    view.subviews.reduce(0) { $0 + 1 + descendants($1) }
}

@Suite(.serialized)
@MainActor struct GridTests {
    @Test func filterLatency() async throws {
        guard let path = ProcessInfo.processInfo.environment["PEEK_GRID_BENCH"] else { return }
        _ = NSApplication.shared
        let owner = Application()
        let viewer = Viewer(appDelegate: owner)
        let window = try #require(viewer.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1160, height: 720))
        let grid = viewer.grid
        viewer.open(URL(fileURLWithPath: path))
        try await until { viewer.index?.final == true || viewer.problem != nil }
        #expect(viewer.problem == nil)
        window.layoutIfNeeded()
        grid.layoutSubtreeIfNeeded()
        print("rows", grid.numberOfRows, "visible",grid.visibleRect,"views",descendants(grid))
        var latency = [Double]()
        var layout = [Double]()
        for i in 0..<14 {
            viewer.search.stringValue = i.isMultiple(of: 2) ? "e" : "Complete"
            let start = CACurrentMediaTime()
            viewer.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            await viewer.filterTask?.value
            window.layoutIfNeeded()
            grid.layoutSubtreeIfNeeded()
            latency.append((CACurrentMediaTime() - start)*1000)
            let t = CACurrentMediaTime()
            grid.reloadData()
            grid.layoutSubtreeIfNeeded()
            layout.append((CACurrentMediaTime() - t)*1000)
            #expect(grid.numberOfRows > 0)
        }
        print("median search through layout ms",(latency.sorted()[6]+latency.sorted()[7])/2,"median reload through layout ms",(layout.sorted()[6]+layout.sorted()[7])/2, "views", descendants(grid))
    }

    @Test func metalViewport() async throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        let rows = (1...2000).map { "\($0),Item \($0) 🎵 東京,\($0 % 2 == 0 ? "Pending" : "Complete"),\($0 * 95)" }
        try (["ID,Product,Status,Amount"] + rows).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let owner = Application()
        let viewer = Viewer(appDelegate: owner)
        let window = try #require(viewer.window)
        defer { window.close() }
        viewer.open(url)
        try await until { viewer.index?.final == true || viewer.problem != nil }
        let grid = viewer.grid
        window.layoutIfNeeded()
        let canvas = try #require(grid.canvas)
        let pipeline = try #require(GridPipeline.shared)
        let renderer = GridRenderer(pipeline: pipeline)
        let first = NSRect(x: 0, y: 0, width: 650, height: 280)
        let last = NSRect(x: 0, y: 1990 * 28, width: 650, height: 280)
        #expect(grid.numberOfRows == 2000)
        #expect(descendants(grid) == 0)
        #expect(canvas.prepare(first, viewer: viewer))
        #expect(!canvas.prepare(last, viewer: viewer))
        try await until { canvas.prepare(last, viewer: viewer) }
        #expect(canvas.page.value(row: 1999, column: 1) == "Item 2000 🎵 東京")
        #expect(canvas.page.records.count <= 30)
        for scale in [1, 2] {
            let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 650 * scale,
                                                                height: 280 * scale, mipmapped: false)
            spec.usage = .renderTarget
            spec.storageMode = .shared
            let target = try #require(pipeline.device.makeTexture(descriptor: spec))
            func render(_ viewport: CGRect) throws -> [UInt32] {
                let command = try #require(try renderer.draw(viewer: viewer, viewport: viewport,
                    scale: CGFloat(scale), target: target, page: canvas.page))
                command.waitUntilCompleted()
                #expect(command.status == .completed)
                var pixels = [UInt32](repeating: 0, count: target.width * target.height)
                target.getBytes(&pixels, bytesPerRow: target.width * 4,
                                from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
                return pixels
            }
            let start = try render(first)
            #expect(Set(start).count > 64)
            #expect(renderer.lastUploadCount > 0)
            let repeatFrame = try render(first)
            #expect(repeatFrame == start)
            #expect(renderer.lastUploadCount == 0)
            let end = try render(last)
            #expect(end != start)
            grid.focusColumn = 2
            grid.selectRowIndexes(IndexSet(integer: 1999), byExtendingSelection: false)
            let selected = try render(last)
            #expect(selected != end)
            #expect(renderer.lastUploadCount == 0)
            grid.deselectAll(nil)
            viewer.changes[1999] = [1: "Edited"]
            let edited = try render(last)
            #expect(edited != end)
            #expect(renderer.lastUploadCount == 1)
            viewer.changes = [:]
        }
        viewer.sortColumn(4, descending: true)
        try await until { viewer.filterTask == nil }
        #expect(viewer.matches?.first == 1999)
        try await until { canvas.prepare(first, viewer: viewer) }
        #expect(canvas.page.value(row: 1999, column: 1) == "Item 2000 🎵 東京")
        viewer.resetView()
        #expect(!canvas.prepare(NSRect(x: 0, y: 500 * 28, width: 400, height: 280), viewer: viewer))
        canvas.resetRows()
        #expect(canvas.page.records.isEmpty)
    }

    @Test func metalFrameTimes() async throws {
        guard let path = ProcessInfo.processInfo.environment["PEEK_GRID_BENCH"] else { return }
        _ = NSApplication.shared
        let owner = Application()
        let viewer = Viewer(appDelegate: owner)
        let window = try #require(viewer.window)
        defer { window.close() }
        viewer.open(URL(fileURLWithPath: path))
        try await until { viewer.index?.final == true || viewer.problem != nil }
        window.layoutIfNeeded()
        try benchmarkScroll(viewer)
    }

    @Test func wholeFilterRowTogglesOnce() throws { try checkFilterClicks() }
}

// Time the complete command synchronously in the benchmark process only.
@MainActor private func benchmarkScroll(_ viewer: Viewer) throws {
    let pipeline = try #require(GridPipeline.shared)
    let renderer = GridRenderer(pipeline: pipeline)
    let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2320, height: 1314, mipmapped: false)
    spec.storageMode = .private
    spec.usage = .renderTarget
    let target = try #require(pipeline.device.makeTexture(descriptor: spec))
    var times = [Double]()
    var gpu = [Double]()
    for i in 0..<128 {
        let viewport = NSRect(x: 0, y: abs(24 - i % 48) * 28, width: 1160, height: 657)
        let start = CACurrentMediaTime()
        let command = try #require(try renderer.draw(viewer: viewer, viewport: viewport, scale: 2, target: target))
        command.waitUntilCompleted()
        let elapsed = (CACurrentMediaTime() - start) * 1000
        if i == 0 { print("Cold frame ms", elapsed, "new runs", renderer.lastUploadCount) }
        if i >= 32 {
            times.append(elapsed)
            gpu.append((command.gpuEndTime - command.gpuStartTime) * 1000)
        }
        #expect(command.status == .completed)
    }
    print("Metal", pipeline.device.name, "scroll frames", times.count, "submit through completion median ms",
          times.sorted()[48], "p95 ms", times.sorted()[91], "GPU median ms", gpu.sorted()[48])
}
