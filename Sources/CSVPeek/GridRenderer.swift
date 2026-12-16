import AppKit
import Metal
import PeekCore

@MainActor final class GridPipeline {
    static let shared: GridPipeline? = {
        do { return try GridPipeline() }
        catch { NSLog("CSV Peek couldn't start Metal: %@", String(describing: error)); return nil }
    }()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let state: MTLRenderPipelineState

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw GridError.device
        }
        self.device = device
        self.queue = queue
        precondition(MemoryLayout<GridQuad>.stride == 48 && MemoryLayout<GridQuad>.alignment == 16)
        let library: MTLLibrary
        if let url = Bundle.main.url(forResource: "Grid", withExtension: "metallib") {
            library = try device.makeLibrary(URL: url)
        } else {
            #if CSVPEEK_BUNDLE
            // Keep local build paths out of distributed executables.
            throw GridError.pipeline
            #else
            // Unbundled SwiftPM builds and tests use the same source as build.zsh.
            guard Bundle.main.bundleURL.pathExtension != "app" else { throw GridError.pipeline }
            let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Grid.metal")
            library = try device.makeLibrary(source: String(contentsOf: source, encoding: .utf8), options: nil)
            #endif
        }
        let spec = MTLRenderPipelineDescriptor()
        spec.vertexFunction = library.makeFunction(name: "gridVertex")
        spec.fragmentFunction = library.makeFunction(name: "gridFragment")
        guard let color = spec.colorAttachments[0] else { throw GridError.pipeline }
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        state = try device.makeRenderPipelineState(descriptor: spec)
    }
}

@MainActor final class GridRenderer {
    let pipeline: GridPipeline
    private var atlas: GridAtlas?
    private let frames = (0..<3).map { _ in GridFrame() }
    private(set) var lastUploadCount = 0

    init(pipeline: GridPipeline) { self.pipeline = pipeline }
    func invalidateText() { atlas = nil }

    // nil means all three slots are busy. Leave the last frame visible and
    // coalesce subsequent input instead of blocking the event loop.
    func draw(viewer: Viewer, viewport: NSRect, scale: CGFloat, target: MTLTexture,
              page: GridPage = GridPage(), drawable: CAMetalDrawable? = nil) throws -> MTLCommandBuffer? {
        guard let frame = frames.first(where: { slot in
            guard let command = slot.command else { return true }
            return command.status == .completed || command.status == .error
        }) else { return nil }
        if frame.command?.status == .error { throw GridError.encoding }
        guard let command = pipeline.queue.makeCommandBuffer() else { throw GridError.encoding }
        let pixels = target.width * target.height
        if let atlas, atlas.scale != scale || atlas.pointSize != viewer.bodyFont.pointSize ||
            atlas.texture.width * atlas.texture.height < pixels {
            self.atlas = nil
        }
        // A resize or a highly fragmented atlas can exhaust the remaining bands.
        // Compact once by preparing the current viewport in a fresh texture.
        for attempt in 0...1 {
            if atlas == nil {
                atlas = try GridAtlas(device: pipeline.device, scale: scale, pointSize: viewer.bodyFont.pointSize,
                                      pixels: pixels)
            }
            guard let atlas, let blit = command.makeBlitCommandEncoder() else { throw GridError.encoding }
            frame.begin()
            atlas.begin()
            defer { blit.endEncoding() }
            do {
                try compose(viewer: viewer, viewport: viewport, width: target.width, height: target.height,
                            atlas: atlas, frame: frame, blit: blit, page: page)
                break
            } catch GridError.capacity where attempt == 0 {
                self.atlas = nil
            }
        }
        lastUploadCount = frame.uploadsThisFrame
        guard let atlas else { throw GridError.encoding }
        let pass = MTLRenderPassDescriptor()
        let bg = NSColor.textBackgroundColor.gridColor
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(Double(bg.x), Double(bg.y), Double(bg.z), 1)
        if !frame.quads.isEmpty {
            let instances = try frame.instanceBuffer(pipeline.device)
            guard let render = command.makeRenderCommandEncoder(descriptor: pass) else { throw GridError.encoding }
            var size = SIMD2(Float(target.width), Float(target.height))
            render.setRenderPipelineState(pipeline.state)
            render.setVertexBuffer(instances, offset: 0, index: 0)
            render.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            render.setFragmentTexture(atlas.texture, index: 0)
            render.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: frame.quads.count)
            render.endEncoding()
        } else if let render = command.makeRenderCommandEncoder(descriptor: pass) {
            render.endEncoding()
        }
        if let drawable { command.present(drawable) }
        frame.command = command
        command.commit()
        return command
    }

    private func compose(viewer: Viewer, viewport: NSRect, width: Int, height: Int,
                         atlas: GridAtlas, frame: GridFrame, blit: MTLBlitCommandEncoder, page: GridPage) throws {
        let grid = viewer.grid
        guard let index = viewer.index, grid.numberOfColumns > 0 else { return }
        let scale = atlas.scale
        func px(_ value: CGFloat) -> Int { Int((value * scale).rounded()) }
        func fill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: SIMD4<Float>,
                  radius: CGFloat = 0, stroke: CGFloat = 0) {
            frame.quads.append(GridQuad(rect: SIMD4(Float(x), Float(y), Float(w), Float(h)), color: color,
                source: SIMD4(-1, 0, Float(radius * scale), Float(stroke * scale))))
        }
        let rowHeight = px(grid.rowHeight + grid.intercellSpacing.height)
        let offset = px(viewport.minY)
        let first = max(0, Int(floor(CGFloat(offset) / CGFloat(rowHeight))))
        let end = max(first, (offset + height + rowHeight - 1) / rowHeight)
        let rowCount = viewer.numberOfRows(in: grid)
        let accent = NSColor.controlAccentColor.gridColor
        var selection = accent
        selection.w = 0.20
        var focus = accent
        focus.w = 0.14
        let alternate = NSColor.alternatingContentBackgroundColors.last?.gridColor ?? NSColor.controlBackgroundColor.gridColor
        let divider = NSColor.separatorColor.gridColor
        let groupBackground = NSColor.controlBackgroundColor.gridColor
        let selected = grid.selectedRow
        let columns = grid.columnIndexes(in: viewport).compactMap { pos -> (Int, Int, Int, DisplayStyle)? in
            guard pos <= index.columns else { return nil }
            let rect = grid.rect(ofColumn: pos)
            let x = px(rect.minX - viewport.minX)
            let right = px(rect.maxX - viewport.minX)
            return (pos, x, right - x, viewer.displayStyle(pos))
        }
        func label(_ raw: String, _ style: RunStyle, _ x: Int, _ y: Int, _ w: Int,
                   padding: Int, right: Bool) throws {
            guard !raw.isEmpty, w > 2 * padding + 4 else { return }
            let key = RunKey(raw: raw.utf8.count > 4096 ? Viewer.preview(raw) : raw, style: style,
                             maxWidth: w - 2 * padding)
            let run = try atlas.run(key, viewer: viewer, frame: frame, blit: blit)
            if var badge = run.badge {
                badge.w = 0.16
                fill(x + px(8), y + px(4), run.width + px(16), rowHeight - px(8), badge, radius: 6)
            }
            let left = right ? x + w - padding - run.width : x + padding
            frame.quads.append(GridQuad(rect: SIMD4(Float(left), Float(y + (rowHeight - atlas.height) / 2),
                Float(run.width), Float(atlas.height)), color: .zero,
                source: SIMD4(Float(run.x), Float(run.y), 0, 0)))
        }

        for row in first..<end {
            let y = row * rowHeight - offset
            if row < rowCount, let id = viewer.groupIndex(row), let title = viewer.groupTitle(id) {
                fill(0, y, width, rowHeight, groupBackground)
                if selected == row { fill(0, y, width, rowHeight, selection) }
                try label(title, .group, 0, y, width, padding: px(12), right: false)
                fill(0, y + rowHeight - 1, width, 1, divider)
                continue
            }
            if !row.isMultiple(of: 2) { fill(0, y, width, rowHeight, alternate) }
            if selected == row { fill(0, y, width, rowHeight, selection) }
            let real = row < rowCount ? (viewer.matches?[row] ?? row) : -1
            let sampleIndex = real + (index.format.header ? 1 : 0)
            let sample = index.format.sample.indices.contains(sampleIndex) ? index.format.sample[sampleIndex] : []
            let edits = viewer.changes[real]
            for (pos, x, w, kind) in columns {
                fill(x + w - 1, y, 1, rowHeight, divider)
                guard real >= 0 else { continue }
                if selected == row && grid.focusColumn == pos && pos > 0 {
                    fill(x + 1, y + 1, w - 2, rowHeight - 2, focus, radius: 3)
                    fill(x + 1, y + 1, w - 2, rowHeight - 2, accent, radius: 3, stroke: 1.5)
                }
                if pos == 0 {
                    try label((real + 1).formatted(), .row, x, y, w, padding: px(10), right: true)
                } else {
                    let raw = edits?[pos - 1] ?? (sample.indices.contains(pos - 1) ? sample[pos - 1] :
                        page.value(row: real, column: pos - 1) ?? "")
                    try label(raw, .value(kind), x, y, w, padding: px(kind == .status ? 16 : 10),
                              right: kind.numeric)
                }
            }
        }
    }
}
