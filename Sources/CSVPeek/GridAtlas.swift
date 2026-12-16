import AppKit
import CoreText
import Metal
import PeekCore

// Identical 16-byte lanes in Grid.metal. Text quads read premultiplied BGRA
// directly. All other quads carry an unpremultiplied color and an optional stroke.
struct GridQuad {
    var rect: SIMD4<Float>
    var color: SIMD4<Float>
    var source: SIMD4<Float>
}

enum GridError: Error { case device, allocation, encoding, capacity, pipeline }

// One slot per frame in flight. Staging and instance buffers are retained for
// reuse, and never written again until this slot's command buffer has finished.
@MainActor final class GridFrame {
    var command: MTLCommandBuffer?
    private var uploads = [MTLBuffer]()
    private var chunk = 0
    private var offset = 0
    private var instances: MTLBuffer?
    private(set) var uploadsThisFrame = 0
    var quads = [GridQuad]()

    func begin() {
        chunk = 0
        offset = 0
        uploadsThisFrame = 0
        quads.removeAll(keepingCapacity: true)
    }

    func upload(_ bitmap: CGContext, width: Int, x: Int, y: Int,
                texture: MTLTexture, blit: MTLBlitCommandEncoder) throws {
        let stride = (width * 4 + 63) & ~63
        let size = stride * bitmap.height
        if chunk < uploads.count && offset + size > uploads[chunk].length {
            chunk += 1
            offset = 0
        }
        if chunk == uploads.count || uploads[chunk].length < size {
            guard let buffer = texture.device.makeBuffer(length: max(1 << 20, size), options: .storageModeShared)
            else { throw GridError.allocation }
            if chunk == uploads.count { uploads.append(buffer) } else { uploads[chunk] = buffer }
        }
        let buffer = uploads[chunk]
        guard let src = bitmap.data else { throw GridError.encoding }
        let dst = buffer.contents() + offset
        for line in 0..<bitmap.height {
            memcpy(dst + line * stride, src + line * bitmap.bytesPerRow, width * 4)
        }
        blit.copy(from: buffer, sourceOffset: offset, sourceBytesPerRow: stride, sourceBytesPerImage: size,
                  sourceSize: MTLSize(width: width, height: bitmap.height, depth: 1), to: texture,
                  destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: x, y: y, z: 0))
        offset += (size + 255) & ~255
        uploadsThisFrame += 1
    }

    func instanceBuffer(_ device: MTLDevice) throws -> MTLBuffer {
        let bytes = quads.count * MemoryLayout<GridQuad>.stride
        if (instances?.length ?? 0) < bytes {
            instances = device.makeBuffer(length: max(65536, bytes * 2), options: .storageModeShared)
        }
        guard let instances else { throw GridError.allocation }
        quads.withUnsafeBytes { data in
            if let base = data.baseAddress { instances.contents().copyMemory(from: base, byteCount: bytes) }
        }
        return instances
    }
}

enum RunStyle: Hashable { case row, group, value(DisplayStyle) }

struct RunKey: Hashable {
    let raw: String
    let style: RunStyle
    let maxWidth: Int
}

struct GridRun {
    let x: Int
    let y: Int
    let width: Int
    let badge: SIMD4<Float>?
}

extension NSColor {
    @MainActor var gridColor: SIMD4<Float> {
        let c = usingColorSpace(.sRGB) ?? .black
        return SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), Float(c.alphaComponent))
    }
}

// Each band holds one line of text runs. Recycle cold bands incrementally, never
// one referenced by this frame. The serial Metal queue orders all atlas writes
// after prior draws, even when the CPU is several frames ahead.
@MainActor final class GridAtlas {
    private struct Band {
        var keys = [RunKey]()
        var used = 0
        var touched = 0
    }
    private var bands: [Band]
    private var cursor = 0
    private var generation = 0
    private var entries = [RunKey: GridRun]()
    private let bitmap: CGContext
    let texture: MTLTexture
    let scale: CGFloat
    let pointSize: CGFloat
    let height: Int

    init(device: MTLDevice, scale: CGFloat, pointSize: CGFloat, pixels: Int) throws {
        self.scale = scale
        self.pointSize = pointSize
        height = Int(ceil((pointSize * 1.45 + 3) * scale))
        let width = max(2048, Int(ceil(2504 * scale)))
        let count = max(12, min(16384 / height, 256, (pixels * 2) / (width * height) + 4))
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: width, height: count * height, mipmapped: false)
        spec.storageMode = .private
        spec.usage = .shaderRead
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let texture = device.makeTexture(descriptor: spec),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: flags) else { throw GridError.allocation }
        self.texture = texture
        self.bitmap = bitmap
        self.bands = Array(repeating: Band(), count: count)
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.setShouldSmoothFonts(false)
        bitmap.setShouldAntialias(true)
    }

    func begin() { generation += 1 }

    private func reserve(_ width: Int) throws -> (Int, Int) {
        if bands[cursor].used + width > texture.width || entries.count >= 32768 {
            var oldest: Int?
            for i in bands.indices where bands[i].touched < generation {
                if bands[i].used == 0 { oldest = i; break }
                if bands[i].touched < (oldest.map { bands[$0].touched } ?? Int.max) { oldest = i }
            }
            guard let oldest else { throw GridError.capacity }
            cursor = oldest
            for key in bands[cursor].keys { entries[key] = nil }
            bands[cursor].keys.removeAll(keepingCapacity: true)
            bands[cursor].used = 0
        }
        let x = bands[cursor].used
        bands[cursor].used += width
        bands[cursor].touched = generation
        return (x, cursor * height)
    }

    func run(_ key: RunKey, viewer: Viewer, frame: GridFrame, blit: MTLBlitCommandEncoder) throws -> GridRun {
        if let existing = entries[key] {
            bands[existing.y / height].touched = generation
            return existing
        }
        let text: String
        let font: NSFont
        var color = NSColor.labelColor
        var badge: SIMD4<Float>?
        switch key.style {
        case .row:
            text = key.raw
            font = viewer.numberFont
            color = .secondaryLabelColor
        case .group:
            text = key.raw
            font = .systemFont(ofSize: pointSize, weight: .semibold)
        case let .value(kind):
            text = Viewer.preview(kind.render(key.raw))
            font = viewer.font(for: kind)
            if kind == .status {
                color = Viewer.statusColor(text)
                badge = color.gridColor
            }
        }
        let attrs: [NSAttributedString.Key:Any] = [.font: font, .foregroundColor: color.usingColorSpace(.sRGB) ?? color]
        let full = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let limit = CGFloat(min(texture.width, key.maxWidth) - 4) / scale
        let line: CTLine
        if CTLineGetTypographicBounds(full, nil, nil, nil) > limit {
            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            line = CTLineCreateTruncatedLine(full, limit, .end, token) ?? token
        } else { line = full }
        let width = min(texture.width, key.maxWidth,
                        Int(ceil(CTLineGetTypographicBounds(line, nil, nil, nil) * scale)) + 4)
        let (x, y) = try reserve(width)
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        bitmap.clear(bounds)
        bitmap.textMatrix = .identity
        let baseline = round((CGFloat(height) - (font.ascender + font.descender) * scale) / 2)
        bitmap.textPosition = CGPoint(x: 2 / scale, y: baseline / scale)
        CTLineDraw(line, bitmap)
        try frame.upload(bitmap, width: width, x: x, y: y, texture: texture, blit: blit)
        let run = GridRun(x: x, y: y, width: width, badge: badge)
        bands[cursor].keys.append(key)
        entries[key] = run
        return run
    }
}
