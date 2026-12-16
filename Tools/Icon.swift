import AppKit

// Artwork is drawn directly into each icon representation. Coordinates are
// measured down from the top left on a 1024-unit artboard.
private let space = CGColorSpace(name: CGColorSpace.sRGB)!

private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
private func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: channels + [alpha])!
}
private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}
private func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x-rx, y: y-ry, width: 2*rx, height: 2*ry), transform: nil)
}
private func path(_ x: CGFloat, _ y: CGFloat) -> CGMutablePath {
    let p = CGMutablePath()
    p.move(to: point(x, y))
    return p
}
private extension CGMutablePath {
    func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        addCurve(to: point(x, y), control1: point(a, b), control2: point(c, d))
    }
}

private struct Artwork {
    let ctx: CGContext
    let pixels: Int
    var small: Bool { pixels <= 32 }
    var scale: CGFloat { CGFloat(max(pixels, 128)) / 1024 }

    func saved(_ draw: () -> Void) {
        ctx.saveGState()
        draw()
        ctx.restoreGState()
    }

    func fill(_ path: CGPath, _ rgb: Int, _ alpha: CGFloat = 1) {
        ctx.setFillColor(color(rgb, alpha))
        ctx.addPath(path)
        ctx.fillPath()
    }

    func line(_ path: CGPath, _ width: CGFloat, _ rgb: Int, _ opacity: CGFloat = 1) {
        ctx.setStrokeColor(color(rgb, opacity))
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }

    func clipped(_ path: CGPath, _ draw: () -> Void) {
        saved {
            ctx.addPath(path)
            ctx.clip()
            draw()
        }
    }

    func gradient(_ path: CGPath, _ colors: [Int], _ start: CGPoint, _ end: CGPoint) {
        let stops = CGGradient(colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil)!
        clipped(path) {
            ctx.drawLinearGradient(stops, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ rgb: Int, _ alpha: CGFloat) {
        let stops = [color(rgb, alpha), color(rgb, 0)] as CFArray
        let gradient = CGGradient(colorsSpace: space, colors: stops, locations: nil)!
        ctx.drawRadialGradient(gradient, startCenter: point(x, y), startRadius: 0,
                               endCenter: point(x, y), endRadius: radius, options: [])
    }

    func shadow(_ path: CGPath, _ dy: CGFloat, _ blur: CGFloat, _ alpha: CGFloat, _ rgb: Int = 0x06193F) {
        saved {
            ctx.setShadow(offset: CGSize(width: 0, height: -dy * scale), blur: blur * scale, color: color(rgb, alpha))
            fill(path, rgb)
        }
    }

    func paired(_ draw: () -> Void) {
        draw()
        saved {
            ctx.translateBy(x: 1024, y: 0)
            ctx.scaleBy(x: -1, y: 1)
            draw()
        }
    }

    func tile() {
        let base = box(100, 100, 824, 824, 189)
        shadow(base, 13, 24, 0.32, 0x001227)
        gradient(base, [0x12DFD6, 0x067DA8, 0x062771], point(345, 100), point(605, 918))
        clipped(base) {
            glow(325, 160, 510, 0x90FFE2, 0.83)
            glow(814, 465, 391, 0x0048DB, 0.55)
            glow(238, 806, 393, 0x013059, 0.94)
            glow(802, 899, 245, 0x3784FF, 0.58)
            line(base, 19, 0x003D78, 0.16)
            line(base, 10, 0xEDFFFF, 0.43)
        }
        mascot()
    }

    func mascot(tab: Bool = false) {
        // Tapered ears with a separate inner rim.
        paired {
            let ear = path(410, 340)
            ear.curve(390, 249, 273, 119, 235, 157)
            ear.curve(197, 195, 215, 384, 327, 435)
            ear.curve(365, 442, 421, 389, 410, 340)
            shadow(ear, 10, 19, 0.28)
            gradient(ear, [0x663235, 0xD46A2C, 0xFFB33C, 0xEB611A], point(237, 155), point(361, 394))
            let inner = path(373, 361)
            inner.curve(357, 296, 290, 212, 262, 206)
            inner.curve(242, 254, 281, 362, 326, 397)
            inner.curve(350, 397, 368, 386, 373, 361)
            gradient(inner, [0x662039, 0xFB7360, 0xFFBD6F], point(272, 212), point(341, 389))
            if !small {
                line(inner, 9, 0xFFC051, 0.79)
                line(ear, 4, 0xFFEBAB, 0.64)
            }
        }
        let head = path(552, 287)
        head.curve(643, 297, 709, 346, 730, 437)
        head.curve(755, 488, 794, 560, 729, 615)
        head.curve(640, 682, 384, 682, 295, 615)
        head.curve(230, 560, 269, 488, 294, 437)
        head.curve(314, 349, 374, 307, 454, 291)
        head.curve(450, 268, 430, 249, 413, 243)
        head.curve(464, 233, 502, 259, 512, 270)
        head.curve(541, 234, 578, 234, 595, 238)
        head.curve(568, 251, 558, 270, 552, 287)
        head.closeSubpath()
        shadow(head, 13, 19, 0.32)
        gradient(head, [0xFFE26D, 0xFFAB35, 0xFC721C, 0xCE3A18], point(410, 258), point(479, 626))
        clipped(head) {
            glow(407, 332, 233, 0xFFF1A3, 0.62)
            glow(687, 503, 174, 0xDF3416, 0.43)
            line(head, 11, 0xFFEDA0, 0.45)
            paired {
                glow(336, 550, 84, 0xF02A28, 0.78)
                if !small {
                    let brow = path(350, 400)
                    brow.curve(359, 384, 382, 375, 402, 379)
                    line(brow, 15, 0xFFF1BF, 0.93)
                    for (x,y) in [(318,533), (339,548), (351,525)] {
                        fill(oval(CGFloat(x), CGFloat(y), 5, 5), 0xFFDF94, 0.8)
                    }
                }
            }
        }
        for x: CGFloat in [396, 628] {
            let eye = oval(x, 468, small ? 46 : 37, small ? 55 : 48)
            gradient(eye, [0x101433, 0x29162A, 0x643126], point(x, 445), point(x, 516))
            if !small { line(eye, 4, 0x331526, 0.8) }
            fill(oval(x-9, 448, small ? 13 : 11, small ? 15 : 12), 0xFFFFFF)
            if !small { fill(oval(x+14, 478, 5, 5), 0xFFEFCF) }
        }
        let muzzle = path(512, 492)
        muzzle.curve(545, 492, 566, 511, 595, 540)
        muzzle.curve(618, 562, 663, 556, 669, 631)
        muzzle.addLine(to: point(355, 631))
        muzzle.curve(361, 556, 406, 562, 429, 540)
        muzzle.curve(458, 511, 479, 492, 512, 492)
        gradient(muzzle, [0xFFFBE2, 0xFFE1A2], point(497, 498), point(519, 608))
        let nose = path(512, 565)
        nose.curve(487, 565, 455, 528, 472, 514)
        nose.curve(486, 501, 538, 501, 552, 514)
        nose.curve(569, 528, 537, 565, 512, 565)
        if !small {
            let smile = path(477, 577)
            smile.curve(494, 588, 509, 575, 512, 561)
            smile.curve(515, 575, 530, 588, 547, 577)
            line(smile, 8, 0x713029)
        }
        gradient(nose, [0x573038, 0x180F23], point(508, 507), point(515, 550))
        if !small { fill(oval(499, 519, 14, 5), 0xFFD0C1, 0.55) }

        sheet(tab: tab)
        guard pixels > 16 else { return }
        paired {
            let paw = path(269, 630)
            paw.curve(269, 553, 399, 553, 399, 630)
            paw.curve(399, 662, 378, 679, 358, 668)
            paw.curve(344, 682, 324, 682, 310, 668)
            paw.curve(290, 679, 269, 662, 269, 630)
            shadow(paw, 9, 16, 0.42, 0x592718)
            gradient(paw, [0xFFE274, 0xFFAA36, 0xED641B], point(329, 571), point(339, 673))
            if !small {
                for x: CGFloat in [310,358] {
                    let crease = path(x, 666)
                    crease.curve(x-4, 654, x-4, 646, x-1, 637)
                    line(crease, 6, 0xA84016, 0.53)
                }
            }
        }
    }

    func sheet(tab: Bool) {
        let board = box(180, 603, 664, 247, 52)
        shadow(box(180, 608, 664, 257, 55), 14, 24, 0.53)
        gradient(box(180, 609, 664, 255, 56), [0x95FCFF, 0x7191C2], point(190, 732), point(815, 855))
        gradient(board, [0xFFFFFF, 0xD7F4FF], point(410, 640), point(524, 853))
        clipped(board) {
            let a = tab ? 0x9696FF : 0x3BE7C5
            let b = tab ? 0x6865EE : 0x00BCA0
            gradient(box(180, 685, 664, 83, 0), [a, b], point(277, 672), point(689, 757))
            let ink = tab ? 0x363885 : 0x066984
            for x: CGFloat in [385, 639] {
                fill(box(x-10, 603, small ? 30 : 18, 250, 0), ink, small ? 0.7 : 0.44)
            }
            for y: CGFloat in [685, 768] {
                fill(box(180, y-8, 664, small ? 22 : 16, 0), ink, 0.5)
            }
            if !small {
                fill(box(449, 715, 126, 23, 11.5), 0xFFFFFF, 0.96)
                line(board, 10, 0xFFFFFF, 0.9)
            }
        }
    }

    // Use a page silhouette so a document is distinct from a running app.
    func document(tab: Bool) {
        let page = path(245, 64)
        page.addLine(to: point(642, 64))
        page.curve(664, 64, 678, 71, 693, 86)
        page.addLine(to: point(831, 224))
        page.curve(845, 238, 852, 253, 852, 275)
        page.addLine(to: point(852, 880))
        page.curve(852, 933, 825, 960, 772, 960)
        page.addLine(to: point(252, 960))
        page.curve(199, 960, 172, 933, 172, 880)
        page.addLine(to: point(172, 144))
        page.curve(172, 91, 199, 64, 245, 64)
        page.closeSubpath()
        shadow(page, 12, 23, 0.26)
        let pale = tab ? 0xDFDEFF : 0xC5F6EE
        let dark = tab ? 0x3432A2 : 0x004858
        let bright = tab ? 0x6863E0 : 0x008982
        gradient(page, [0xFFFFFF, 0xF8FAFF, pale], point(512, 64), point(512, 650))
        clipped(page) {
            let fold = path(654, 50)
            fold.addLine(to: point(654, 186))
            fold.curve(654, 234, 683, 262, 731, 262)
            fold.addLine(to: point(869, 262))
            fold.addLine(to: point(869, 50))
            fold.closeSubpath()
            shadow(fold, 9, 20, 0.23)
            gradient(fold, [0xFFFFFF, 0xBBC8DE], point(651, 264), point(763, 140))
            gradient(box(171, 667, 682, 300, 0), [bright, dark], point(193, 686), point(823, 948))
            line(page, 10, 0x4D6A89, 0.3)
        }
        if small {
            saved {
                ctx.translateBy(x: 116, y: -170)
                ctx.scaleBy(x: 0.774, y: 0.92)
                sheet(tab: tab)
            }
        } else {
            saved {
                ctx.translateBy(x: 154, y: 134)
                ctx.scaleBy(x: 0.7, y: 0.7)
                mascot(tab: tab)
            }
        }
        if pixels == 16 {
            if tab {
                let arrow = path(340, 810)
                arrow.addLine(to: point(645, 810))
                arrow.move(to: point(551, 727))
                arrow.addLine(to: point(645, 810))
                arrow.addLine(to: point(551, 893))
                line(arrow, 66, 0xFFFFFF)
            } else {
                fill(oval(521, 776, 78, 72), 0xFFFFFF)
                let comma = path(569, 786)
                comma.curve(569, 840, 545, 873, 462, 898)
                line(comma, 60, 0xFFFFFF)
            }
        } else {
            let font = NSFont.systemFont(ofSize: small ? 240 : 176, weight: .bold)
            let label = NSAttributedString(string: tab ? "TSV" : "CSV", attributes: [
                .font: font, .foregroundColor: NSColor.white, .kern: small ? 0 : 5
            ])
            let row = CTLineCreateWithAttributedString(label)
            let bounds = CTLineGetBoundsWithOptions(row, .useGlyphPathBounds)
            saved {
                ctx.translateBy(x: 512 - bounds.midX, y: (small ? 811 : 841) + bounds.midY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.textMatrix = .identity
                ctx.textPosition = .zero
                CTLineDraw(row, ctx)
            }
        }
    }
}

private func render(_ name: String, pixels: Int) throws -> Data {
    // Supersample small sizes so curves stay smooth in Finder list view.
    let side = max(pixels, 128)
    func bitmap(_ size: Int) -> CGContext {
        CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    let context = bitmap(side)
    let art = Artwork(ctx: context, pixels: pixels)
    context.translateBy(x: 0, y: CGFloat(side))
    context.scaleBy(x: CGFloat(side)/1024, y: -CGFloat(side)/1024)
    if name == "AppIcon" { art.tile() }
    else { art.document(tab: name == "TSV") }
    var image = context.makeImage()!
    if side != pixels {
        let output = bitmap(pixels)
        output.interpolationQuality = .high
        output.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        image = output.makeImage()!
    }
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return png
}

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for name in ["AppIcon", "CSV", "TSV"] {
    let directory = root.appendingPathComponent(name + ".iconset")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        for factor in [1, 2] {
            let file = "icon_\(size)x\(size)\(factor == 2 ? "@2x" : "").png"
            try render(name, pixels: size * factor).write(to: directory.appendingPathComponent(file))
        }
    }
}
