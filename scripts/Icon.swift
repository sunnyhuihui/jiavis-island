import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        let factor = CGFloat(n) / 1024
        context.cgContext.scaleBy(x: factor, y: factor)
        let tile = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 192, yRadius: 192)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -14)
        shadow.shadowBlurRadius = 22 * factor
        shadow.shadowColor = .black.withAlphaComponent(0.36)
        shadow.set()
        NSColor.black.setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: [NSColor(srgbRed: 0.21, green: 0.28, blue: 0.30, alpha: 1),
                            NSColor(srgbRed: 0.055, green: 0.08, blue: 0.105, alpha: 1),
                            NSColor(srgbRed: 0.035, green: 0.038, blue: 0.061, alpha: 1)])!
            .draw(in: tile, angle: -66)
        tile.lineWidth = 6
        NSColor.white.withAlphaComponent(0.17).setStroke()
        tile.stroke()
        if n > 48 {
            let notch = NSBezierPath(roundedRect: NSRect(x: 375, y: 860, width: 274, height: 86), xRadius: 33, yRadius: 33)
            tile.addClip()
            NSColor.black.withAlphaComponent(0.72).setFill()
            notch.fill()
        }
        let j = NSBezierPath()
        j.move(to: NSPoint(x: 330, y: 470))
        j.curve(to: NSPoint(x: 694, y: 470), controlPoint1: NSPoint(x: 330, y: 221), controlPoint2: NSPoint(x: 694, y: 221))
        j.line(to: NSPoint(x: 694, y: 705))
        j.lineWidth = 130
        j.lineCapStyle = .round
        let glow = NSShadow()
        glow.shadowOffset = .zero
        glow.shadowBlurRadius = 55 * factor
        glow.shadowColor = NSColor(srgbRed: 0.29, green: 0.97, blue: 0.77, alpha: 0.33)
        NSGraphicsContext.saveGraphicsState()
        glow.set()
        NSColor(srgbRed: 0.36, green: 0.95, blue: 0.79, alpha: 1).setStroke()
        j.stroke()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: 254, y: 630, width: 152, height: 152)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(filename))
    }
}
