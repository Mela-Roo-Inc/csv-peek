import AppKit
import Metal
import PeekCore

// A single viewport-sized surface over the table's clip view. AppKit still owns
// header tracking, hit testing, keyboard navigation, scrollbars and accessibility.
@MainActor final class GridCanvas: NSView {
    private weak var grid: Grid?
    private let metal = CAMetalLayer()
    private let renderer: GridRenderer
    private var retryPending = false
    private(set) var page = GridPage()
    private var previousPage = GridPage()
    private var pageTask: Task<Void, Never>?
    private var requestedRows = [Int]()
    private var requestedColumns = 0..<0

    init?(grid: Grid, scroll: NSScrollView) {
        guard let pipeline = GridPipeline.shared else { return nil }
        renderer = GridRenderer(pipeline: pipeline)
        self.grid = grid
        super.init(frame: scroll.contentView.frame)
        setAccessibilityElement(false)
        wantsLayer = true
        metal.device = pipeline.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        metal.framebufferOnly = true
        metal.maximumDrawableCount = 3
        metal.allowsNextDrawableTimeout = true
        layer?.addSublayer(metal)
        scroll.addSubview(self, positioned: .above, relativeTo: scroll.contentView)
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(changed), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: grid)
        changed()
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    @objc func changed() {
        guard let scroll = superview as? NSScrollView else { return }
        var rect = scroll.contentView.frame
        if let header = grid?.headerView, let container = header.superview {
            let headerRect = scroll.convert(container.bounds, from: container)
            if rect.intersects(headerRect) {
                let top = min(rect.maxY, headerRect.maxY)
                rect.size.height = max(0, rect.maxY - top)
                rect.origin.y = top
            }
        }
        if frame != rect { frame = rect }
        if let grid, let viewer = grid.viewer, viewer.index?.final == true, !bounds.isEmpty {
            _ = prepare(grid.convert(bounds, from: self), viewer: viewer)
        }
        needsDisplay = true
    }

    func resetRows() {
        pageTask?.cancel()
        pageTask = nil
        page = GridPage()
        previousPage = GridPage()
        requestedRows = []
        renderer.invalidateText()
        needsDisplay = true
    }

    // The initial sample is already decoded. Beyond it, warm one screen on
    // either side in view order. Only originals are shared across sort/filter
    // changes. No descriptor reads or CSV parsing in the draw pass.
    func prepare(_ viewport: NSRect, viewer: Viewer) -> Bool {
        guard let index = viewer.index, let source = viewer.source else { return false }
        let grid = viewer.grid
        let sampleCount = max(0, index.format.sample.count - (index.format.header ? 1 : 0))
        let count = viewer.numberOfRows(in: grid)
        guard count > 0, index.count > sampleCount else { return true }
        let rowHeight = grid.rowHeight + grid.intercellSpacing.height
        let first = max(0, Int(floor(viewport.minY / rowHeight)))
        let end = min(count, Int(ceil(viewport.maxY / rowHeight)))
        let visibleColumns = grid.columnIndexes(in: viewport)
        guard first < end, let left = visibleColumns.first, let right = visibleColumns.last, right > 0 else { return true }
        let columns = max(0, left - 1)..<right
        func sourceRow(_ i: Int) -> Int { viewer.matches?[i] ?? i }
        func ready(_ i: Int) -> Bool {
            let row = sourceRow(i)
            return row < sampleCount || (page.columns == columns && page.records[row] != nil)
        }
        // A direction change typically swaps two disjoint sets of originals.
        // Retain the last viewport so a repeat click needs no file reads.
        if !(first..<end).allSatisfy(ready), previousPage.columns == columns,
           (first..<end).allSatisfy({ sourceRow($0) < sampleCount || previousPage.records[sourceRow($0)] != nil }) {
            swap(&page, &previousPage)
        }
        let visibleReady = (first..<end).allSatisfy(ready)
        let margin = min(64, end - first)
        // Refill before the last prefetched line reaches either edge. During
        // continuous scroll a pending read may already cover the new viewport.
        let nearby = max(0, first - margin / 3)..<min(count, end + margin / 3)
        if visibleReady && nearby.allSatisfy(ready) {
            pageTask?.cancel()
            pageTask = nil
            return true
        }
        if pageTask != nil && requestedColumns == columns &&
            (visibleReady || (first..<end).allSatisfy({ ready($0) || requestedRows.contains(sourceRow($0)) })) {
            return visibleReady
        }
        let range = max(0, first - margin)..<min(count, end + margin)
        let rows = range.map(sourceRow).filter { $0 >= sampleCount && $0 >= 0 }
        pageTask?.cancel()
        requestedRows = rows
        requestedColumns = columns
        let previous = page
        let version = viewer.revision
        pageTask = Task.detached(priority: .userInitiated) { [weak self, weak viewer] in
            do {
                let next = try previous.loading(rows: rows, columns: columns, source: source, index: index)
                await self?.publish(next)
            } catch is CancellationError {} catch {
                if !Task.isCancelled { await viewer?.failed(error.localizedDescription, version: version) }
            }
        }
        return visibleReady
    }

    private func publish(_ next: GridPage) {
        guard !Task.isCancelled else { return }
        pageTask = nil
        previousPage = page
        page = next
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderer.invalidateText()
        needsDisplay = true
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    private func retry() {
        guard !retryPending else { return }
        retryPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(8)) { [weak self] in
            self?.retryPending = false
            self?.needsDisplay = true
        }
    }

    override func updateLayer() {
        guard let grid, let viewer = grid.viewer, let window, !bounds.isEmpty, viewer.index != nil else {
            metal.isHidden = true
            return
        }
        let viewport = grid.convert(bounds, from: self)
        guard prepare(viewport, viewer: viewer) else { return }
        let scale = window.backingScaleFactor
        let size = convertToBacking(bounds).size
        guard size.width >= 1, size.height >= 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        metal.isHidden = false
        metal.frame = bounds
        metal.contentsScale = scale
        if metal.drawableSize != size { metal.drawableSize = size }
        guard let drawable = metal.nextDrawable() else { retry(); return }
        do {
            if try renderer.draw(viewer: viewer, viewport: viewport, scale: scale,
                                 target: drawable.texture, page: page, drawable: drawable) == nil { retry() }
        } catch {
            // Retain a usable, cell-based native table if Metal is unavailable.
            NSLog("CSV Peek switched to native drawing: %@", String(describing: error))
            grid.canvas = nil
            removeFromSuperview()
            grid.needsDisplay = true
        }
    }
}
