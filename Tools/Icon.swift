import AppKit

func color(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat((rgb >> 16) & 255)/255, green: CGFloat((rgb >> 8) & 255)/255,
            blue: CGFloat(rgb & 255)/255, alpha: 1)
}

func icon(_ px: Int, to file: URL) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(px)/1024, y: CGFloat(px)/1024)
    func shape(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x:x,y:y,width:w,height:h), xRadius:r, yRadius:r)
    }
    func shadow(_ y: CGFloat, _ blur: CGFloat, _ value: CGFloat) {
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: y)
        shadow.shadowBlurRadius = blur
        shadow.shadowColor = NSColor.black.withAlphaComponent(value)
        shadow.set()
    }
    let base = shape(100,100,824,824,188)
    NSGraphicsContext.saveGraphicsState()
    shadow(-12,18,0.28)
    color(0x013640).setFill()
    base.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0x36dfc4),color(0x029c9b), color(0x06566b)])!.draw(in: base, angle: 282)
    NSColor.white.withAlphaComponent(0.45).setStroke()
    base.lineWidth = 4
    base.stroke()
    NSGraphicsContext.saveGraphicsState()
    shadow(-14,24,0.28)
    let sheet = shape(210,272,604,480,65)
    NSColor.white.setFill()
    sheet.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    sheet.addClip()
    color(0xd9fffa).setFill()
    NSRect(x:210,y:632,width:604,height:120).fill()
    color(0x99e5dc).setFill()
    NSRect(x:210,y:392,width:604,height:120).fill()
    color(0x087a80).setFill()
    for y in [392,512,632] { NSRect(x:210,y:y-10,width:604,height:20).fill() }
    for x in [380,617] { NSRect(x:x-10,y:272,width:20,height:480).fill() }
    color(0x078088).setFill()
    for (x,w) in [(256,80),(426,146),(663,103)] { shape(CGFloat(x),677,CGFloat(w),30,15).fill() }
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    shadow(-9,15,0.28)
    let lens = NSBezierPath()
    lens.move(to: NSPoint(x:697,y:364)); lens.line(to: NSPoint(x:817,y:244))
    lens.lineCapStyle = .round; lens.lineWidth = 76
    color(0x103449).setStroke(); lens.stroke()
    let ring = NSBezierPath(ovalIn:NSRect(x:411,y:289,width:326,height:326))
    color(0xe7fffc).setFill(); ring.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    ring.addClip()
    color(0x59decb).setFill(); NSRect(x:400,y:375,width:350,height:154).fill()
    color(0x048083).setFill()
    for y in [375,529] { NSRect(x:400,y:y-12,width:350,height:24).fill() }
    shape(485,430,178,44,22).fill()
    NSGraphicsContext.restoreGraphicsState()
    color(0x103449).setStroke(); ring.lineWidth = 44; ring.stroke()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: file)
}
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16,32,128,256,512] {
    for factor in [1,2] {
        try icon(size*factor, to: dir.appendingPathComponent("icon_\(size)x\(size)\(factor == 2 ? "@2x" : "").png"))
    }
}
