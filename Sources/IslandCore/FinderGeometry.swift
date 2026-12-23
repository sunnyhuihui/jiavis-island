import Foundation
import CoreGraphics

/// A press on a toolbar item or file is not evidence that the window is
/// moving. Arm only after seeing the matched window actually translate.
public struct FinderDrag {
    private let origin: CGRect
    private let down: CGPoint
    private var last: CGRect
    private var confirmed = false
    private var resized = false

    public init?(window: CGRect, pointer: CGPoint) {
        guard window.insetBy(dx:7,dy:5).contains(pointer), window.maxY-pointer.y <= 56 else { return nil }
        origin = window
        last = window
        down = pointer
    }

    public mutating func observe(_ frame: CGRect) {
        if frame.size != origin.size { resized = true }
        if frame.origin != origin.origin { confirmed = true }
        last = frame
    }

    public var followsPointer: Bool { confirmed && !resized }

    public func position(at pointer: CGPoint) -> CGRect? {
        guard followsPointer else { return nil }
        let predicted = origin.offsetBy(dx:round(pointer.x-down.x),dy:round(pointer.y-down.y))
        // Ignore jumps across screens, snapping and atypical cursor warps.
        guard abs(predicted.minX-last.minX) < 150, abs(predicted.minY-last.minY) < 150 else { return nil }
        return predicted
    }
}

public enum FinderGeometry {
    public static let height: CGFloat = 32
    public static let minimum: CGFloat = 244

    /// AX coordinates grow downwards from the primary display, including on
    /// displays placed above it or to its left.
    public static func cocoa(_ ax: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x:ax.minX,y:primaryTop - ax.maxY,width:ax.width,height:ax.height)
    }

    /// A confirmed drag can outrun a WindowServer read. Do not put the strip
    /// back on the previous display until a new measurement agrees with it.
    public static func moving(window: CGRect, drag: FinderDrag?, pointer: CGPoint,
                              visible: [CGRect]) -> CGRect? {
        if let drag, drag.followsPointer {
            guard let predicted = drag.position(at:pointer) else { return nil }
            return above(window:predicted,visible:visible)
        }
        return above(window:window,visible:visible)
    }

    /// On stacked displays the title bar may already be on the next screen
    /// while most of the content is still on the previous one.
    public static func above(window: CGRect, visible: [CGRect]) -> CGRect? {
        var best: CGRect?
        var width: CGFloat = 0
        for screen in visible {
            let overlap = window.intersection(screen).width
            guard overlap > width,
                  let strip = frame(window:window,visible:screen,toolbar:nil,controls:[]) else { continue }
            best = strip
            width = overlap
        }
        return best
    }

    /// Prefer the space immediately above the window. When tiled or maximised
    /// only use a verified, unoccupied stretch of the native toolbar.
    public static func frame(window: CGRect, visible: CGRect, toolbar: CGRect?,
                             controls: [CGRect]) -> CGRect? {
        guard window.width >= minimum, window.height > 85, !visible.isEmpty else { return nil }
        let range = window.intersection(visible)
        guard range.width >= minimum, range.height >= 80 else { return nil }
        if window.maxY + height <= visible.maxY {
            // Meet the title bar at its top edge, inset from the window corners.
            let width = floor(min(980,max(minimum,range.width-40)))
            return CGRect(x:round(range.midX-width/2),y:window.maxY,width:width,height:height)
        }
        guard let toolbar, toolbar.height >= height, !controls.isEmpty else { return nil }
        let band = toolbar.intersection(range).insetBy(dx:16,dy:0)
        guard band.width >= minimum, band.height >= height,
              controls.contains(where:{ $0.intersects(band) }) else { return nil }
        var x = band.minX
        var longest: CGFloat = 0
        var left = x
        for rect in controls.filter({ $0.intersects(band) }).sorted(by:{ $0.minX < $1.minX }) {
            let gap = rect.minX - 6 - x
            if gap > longest { longest = gap; left = x }
            x = max(x,rect.maxX + 6)
        }
        if band.maxX - x > longest { longest = band.maxX - x; left = x }
        guard longest >= minimum else { return nil }
        let width = min(880, floor(longest))
        return CGRect(x:ceil(left+(longest-width)/2),y:floor(band.midY-height/2),width:width,height:height)
    }
}
