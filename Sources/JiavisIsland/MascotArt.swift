import AppKit

/// Shared vector drawing for the app icon and the small companions.
/// Coordinates are in a 100-point square with an upward Y axis.
enum MascotArt {
    static func draw(warm: Bool, eyes: Bool) {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed:CGFloat(hex >> 16)/255,green:CGFloat((hex >> 8) & 255)/255,
                    blue:CGFloat(hex & 255)/255,alpha:1)
        }
        func ellipse(_ r: NSRect, _ fill: NSColor) {
            fill.setFill()
            NSBezierPath(ovalIn:r).fill()
        }
        if eyes {
            for (x,y) in [(24.0,34.0),(54.0,37.0)] {
                ellipse(NSRect(x:x,y:y,width:27,height:31),.white)
                let offset: CGFloat = warm ? 3 : 9
                ellipse(NSRect(x:x+offset,y:y+3,width:15.5,height:21),color(0x141739))
                ellipse(NSRect(x:x+offset+3,y:y+16,width:4.5,height:5),.white)
            }
            return
        }
        let path = NSBezierPath()
        path.move(to:NSPoint(x:9,y:29))
        path.curve(to:NSPoint(x:17,y:70),controlPoint1:NSPoint(x:1,y:42),controlPoint2:NSPoint(x:2,y:59))
        path.curve(to:NSPoint(x:47,y:85),controlPoint1:NSPoint(x:28,y:79),controlPoint2:NSPoint(x:38,y:76))
        path.curve(to:NSPoint(x:81,y:75),controlPoint1:NSPoint(x:56,y:99),controlPoint2:NSPoint(x:80,y:95))
        path.curve(to:NSPoint(x:94,y:42),controlPoint1:NSPoint(x:83,y:65),controlPoint2:NSPoint(x:98,y:59))
        path.curve(to:NSPoint(x:48,y:10),controlPoint1:NSPoint(x:90,y:19),controlPoint2:NSPoint(x:72,y:6))
        path.curve(to:NSPoint(x:9,y:29),controlPoint1:NSPoint(x:34,y:12),controlPoint2:NSPoint(x:19,y:13))
        path.close()
        let palette = warm ? [0xFFDF80,0xFF9C66,0xFA6491,0xCF5ED3] : [0xA1FFE9,0x53E2E1,0x4F9DFF,0x795EEB]
        NSGradient(colors:palette.map(color))!.draw(in:path,angle:-112)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSGradient(starting:.white.withAlphaComponent(0.55),ending:.white.withAlphaComponent(0))!
            .draw(fromCenter:NSPoint(x:55,y:96),radius:0,toCenter:NSPoint(x:50,y:93),radius:48,options:[])
        NSGraphicsContext.restoreGraphicsState()
        color(0xFFFFFF).withAlphaComponent(0.32).setStroke()
        path.lineWidth = 1.4
        path.stroke()
        ellipse(NSRect(x:17,y:30,width:11,height:5),color(0xFF96B4).withAlphaComponent(0.83))
        ellipse(NSRect(x:77,y:33,width:10,height:5),color(0xFF96B4).withAlphaComponent(0.83))
        let smile = NSBezierPath()
        smile.move(to:NSPoint(x:46,y:28))
        smile.curve(to:NSPoint(x:58,y:29),controlPoint1:NSPoint(x:49,y:23),controlPoint2:NSPoint(x:55,y:23))
        smile.lineWidth = 3.6
        smile.lineCapStyle = .round
        color(0x212353).setStroke()
        smile.stroke()
        let gleam = NSBezierPath()
        gleam.move(to:NSPoint(x:55,y:83))
        gleam.curve(to:NSPoint(x:68,y:84),controlPoint1:NSPoint(x:59,y:87),controlPoint2:NSPoint(x:64,y:87))
        gleam.lineWidth = 4.2
        gleam.lineCapStyle = .round
        NSColor.white.withAlphaComponent(0.72).setStroke()
        gleam.stroke()
    }
}
