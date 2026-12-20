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
        context.cgContext.translateBy(x:99, y:86)
        context.cgContext.scaleBy(x:8.2, y:8.2)
        MascotArt.draw(warm:false,eyes:false)
        MascotArt.draw(warm:false,eyes:true)
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(filename))
    }
}
