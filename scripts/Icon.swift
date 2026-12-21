import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
guard let master = NSImage(contentsOfFile: "Resources/Jarvis01.png") else {
    throw CocoaError(.fileReadCorruptFile)
}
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
        NSGradient(colors: [.white, NSColor(srgbRed:0.965,green:0.966,blue:0.99,alpha:1)])!
            .draw(in:tile,angle:-75)
        tile.lineWidth = 4
        NSColor.black.withAlphaComponent(0.05).setStroke()
        tile.stroke()
        // Keep the master at 3:2. The small companion is 51% of the main character.
        NSColor(srgbRed:0.17,green:0.14,blue:0.23,alpha:0.075).setFill()
        NSBezierPath(ovalIn:NSRect(x:191,y:209,width:642,height:54)).fill()
        context.imageInterpolation = .high
        master.draw(in:NSRect(x:56,y:204,width:912,height:608))
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(filename))
    }
}
