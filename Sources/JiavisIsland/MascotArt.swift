import AppKit

/// Jarvis 01 is exported from docs/design/Jarvis-01.html at design time.
/// The app only loads ten small transparent layers and reuses them everywhere.
enum MascotArt {
    enum Expression: String, CaseIterable { case work, wait, sleep }

    private static let layers: [String:NSImage] = {
        let folder = Artwork.resources.appendingPathComponent("Jarvis01")
        var result = [String:NSImage]()
        for character in ["jarvis","buddy"] {
            for part in ["day","night"] + Expression.allCases.map(\.rawValue) {
                let key = character + "-" + part
                result[key] = NSImage(contentsOf:folder.appendingPathComponent(key + ".png"))
            }
        }
        return result
    }()

    static func body(buddy: Bool, night: Bool) -> NSImage? {
        layers[(buddy ? "buddy" : "jarvis") + (night ? "-night" : "-day")]
    }

    static func face(buddy: Bool, expression: Expression) -> NSImage? {
        layers[(buddy ? "buddy-" : "jarvis-") + expression.rawValue]
    }

    /// A single character keeps the eyes legible in the small menu bar slot.
    static let menuIcon: NSImage = {
        let image = NSImage(size:NSSize(width:19,height:19),flipped:false) { rect in
            body(buddy:false,night:false)?.draw(in:rect)
            face(buddy:false,expression:.work)?.draw(in:rect)
            return true
        }
        image.accessibilityDescription = "jiavis-island"
        return image
    }()
}
