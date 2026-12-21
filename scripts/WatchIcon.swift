import AppKit
import ImageIO
import UniformTypeIdentifiers

// The same Jarvis 01 duo as the desktop, inset to survive watchOS's circular mask.
let master = URL(fileURLWithPath:"Resources/Jarvis01.png")
let target = URL(fileURLWithPath:"Watch/Assets.xcassets/AppIcon.appiconset/JarvisWatch.png")
guard let source = CGImageSourceCreateWithURL(master as CFURL,nil),
      let art = CGImageSourceCreateImageAtIndex(source,0,nil),
      let space = CGColorSpace(name:CGColorSpace.sRGB),
      let ctx = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:0,
                          space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),
      let dst = CGImageDestinationCreateWithURL(target as CFURL,UTType.png.identifier as CFString,1,nil)
else { throw CocoaError(.fileReadCorruptFile) }
let colors = [CGColor(red:1,green:1,blue:1,alpha:1),CGColor(red:0.89,green:0.94,blue:1,alpha:1)]
ctx.drawLinearGradient(CGGradient(colorsSpace:space,colors:colors as CFArray,locations:nil)!,
                       start:CGPoint(x:512,y:1024),end:CGPoint(x:512,y:0),options:[])
ctx.interpolationQuality = .high
ctx.draw(art,in:CGRect(x:-22,y:156,width:1068,height:712))
CGImageDestinationAddImage(dst,ctx.makeImage()!,nil)
guard CGImageDestinationFinalize(dst) else { throw CocoaError(.fileWriteUnknown) }

let duo = URL(fileURLWithPath:"Watch/Assets.xcassets/Duo.imageset/Jarvis01.png")
let small = CGContext(data:nil,width:240,height:160,bitsPerComponent:8,bytesPerRow:0,
                      space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
small.interpolationQuality = .high
small.draw(art,in:CGRect(x:0,y:0,width:240,height:160))
let output = CGImageDestinationCreateWithURL(duo as CFURL,UTType.png.identifier as CFString,1,nil)!
CGImageDestinationAddImage(output,small.makeImage()!,nil)
guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
