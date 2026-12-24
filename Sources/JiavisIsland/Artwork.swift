import AppKit
import ImageIO
import SwiftUI
import IslandCore

final class Artwork: ObservableObject {
    static let labels = ["jarvis":"Jarvis", "buddy":"小伙伴"].merging(Bridge.providers) { a,_ in a }
    private let folder: URL
    @Published private(set) var personal = [String:NSImage]()
    static let resources: URL = {
        var directory = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
        #if DEBUG
        if !FileManager.default.fileExists(atPath:directory.path) {
            directory = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources")
        }
        #endif
        return directory
    }()
    private static let brandIcons: [String:NSImage] = {
        let directory = resources.appendingPathComponent("AgentIcons")
        var icons = [String:NSImage]()
        for key in Bridge.providers.keys {
            if key == "antigravity" {
                if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.google.antigravity")
                    ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.google.antigravity-ide") {
                    icons[key] = NSWorkspace.shared.icon(forFile:app.path)
                } else {
                    icons[key] = NSImage(systemSymbolName:"mountain.2.fill",accessibilityDescription:"Antigravity")
                }
                continue
            }
            let name = key == "copilot" ? "githubcopilot" : key
            guard let image = NSImage(contentsOf:directory.appendingPathComponent(name + ".png")) else { continue }
            image.size = NSSize(width:72,height:72)
            icons[key] = image
        }
        return icons
    }()

    init(root: URL) {
        folder = root.appendingPathComponent("Avatars", isDirectory:true)
        for key in Self.labels.keys {
            let url = file(key)
            if FileManager.default.fileExists(atPath:url.path), let image = try? Self.thumbnail(url) {
                personal[key] = NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
            }
        }
    }

    private func file(_ key: String) -> URL { folder.appendingPathComponent(key + ".png") }

    private static func thumbnail(_ url: URL) throws -> CGImage {
        let meta = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard url.isFileURL, meta.isRegularFile == true, (meta.fileSize ?? .max) <= 16 * 1024 * 1024,
              let src = CGImageSourceCreateWithURL(url as CFURL,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:256
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    /// Store a bounded local raster, without the original name, path or EXIF.
    func set(_ url: URL?, for key: String) throws {
        guard Self.labels[key] != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        let path = file(key)
        if let url {
            let cg = try Self.thumbnail(url)
            let bitmap = NSBitmapImageRep(cgImage:cg)
            guard let data = bitmap.representation(using:.png, properties:[:]) else { throw CocoaError(.fileWriteUnknown) }
            try LocalData.ensure(folder)
            try data.write(to:path,options:.atomic)
            personal[key] = NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
        } else {
            if FileManager.default.fileExists(atPath:path.path) { try FileManager.default.removeItem(at:path) }
            personal[key] = nil
        }
    }

    func icon(_ key: String) -> NSImage? { personal[key] ?? Self.brandIcons[key] }
}

struct ProviderLogo: View {
    @ObservedObject var book: Artwork
    let provider: String
    var size: CGFloat = 32
    var body: some View {
        let key = provider == "Gemini" ? "gemini" : Bridge.providers.first(where:{ $0.value == provider })?.key ?? "custom"
        let fill = key == "claude" ? Color(red:1,green:0.93,blue:0.85) : Color.white
        let full = ["codex","workbuddy","codebuddy"].contains(key) || book.personal[key] != nil
        ZStack {
            RoundedRectangle(cornerRadius:size*0.27, style:.continuous).fill(book.icon(key) != nil ? fill : Color.wash)
            if let image = book.icon(key) {
                Image(nsImage:image).resizable().interpolation(.high).scaledToFit()
                    .padding(full ? 0 : size*0.13)
            } else {
                Image(systemName:"terminal").font(.system(size:size*0.48,weight:.semibold)).foregroundStyle(Color.muted)
            }
        }.frame(width:size,height:size)
            .clipShape(RoundedRectangle(cornerRadius:size*0.27,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:size*0.27,style:.continuous).strokeBorder(.black.opacity(0.07)))
            .accessibilityHidden(true)
    }
}

enum CrownVisibility: String, CaseIterable {
    case always, active, hidden
    var title: String {
        switch self {
        case .always: return "始终显示"
        case .active: return "仅工作时"
        case .hidden: return "隐藏"
        }
    }
    func shows(active: @autoclosure () -> Bool) -> Bool { self == .always || (self == .active && active()) }
}

enum MascotStyle: String, CaseIterable {
    case automatic = "自动", solo = "单人", duo = "双人", providers = "Agent"
}

struct CrownFaces: View {
    @ObservedObject var model: IslandModel
    var preview = false
    private var agents: [String] {
        if preview { return ["Codex","Claude Code"] }
        var names = [String]()
        for item in model.activity where item.isLive && !names.contains(item.provider) {
            names.append(item.provider)
            if names.count == 2 { break }
        }
        return names
    }

    var body: some View {
        let active = preview ? 2 : model.working + model.waiting
        let size = preview ? 32 : min(model.top-4,24)
        HStack(spacing:0) {
            if model.mascotStyle == .providers && !agents.isEmpty {
                ForEach(agents,id:\.self) { name in
                    ProviderLogo(book:model.artwork,provider:name,size:size*0.79).padding(.horizontal,1)
                }
            } else {
                let expression: MascotArt.Expression = !preview && model.waiting > 0 ? .wait : active == 0 ? .sleep : .work
                Mascot(book:model.artwork,size:size,active:model.animate,expression:expression)
                if model.mascotStyle == .duo || model.mascotStyle == .automatic && active > 1 {
                    // Compact layout from the editor's notch preview, 48 and 43 units.
                    Mascot(book:model.artwork,size:size*43/48,buddy:true,active:model.animate,expression:expression)
                        .padding(.leading,size*3.5/48).offset(y:size/24)
                }
            }
        }
    }
}

/// The master composition uses a 51% companion with its center below and
/// to the right of Jarvis. Compact buttons use just the main character.
struct JarvisLogo: View {
    @ObservedObject var book: Artwork
    let size: CGFloat
    var active = false

    var body: some View {
        HStack(spacing:-size*0.1412) {
            Mascot(book:book,size:size,active:active)
            if book.personal["jarvis"] == nil || book.personal["buddy"] != nil {
                Mascot(book:book,size:size*0.51,buddy:true,active:active).offset(y:size*0.2016)
            }
        }
    }
}

struct Mascot: View {
    @ObservedObject var book: Artwork
    var size: CGFloat
    var buddy = false
    var active = false
    var expression: MascotArt.Expression = .work
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        Companion(image:book.personal[buddy ? "buddy" : "jarvis"],buddy:buddy,night:scheme == .dark,
                  animate:active && !still && !lowPower,expression:expression)
            .frame(width:size,height:size).accessibilityHidden(true)
            .onReceive(NotificationCenter.default.publisher(for:.NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
    }
}

/// The render server moves the pupils and the body. No frame loop runs in SwiftUI.
private struct Companion: NSViewRepresentable {
    let image: NSImage?
    let buddy: Bool
    let night: Bool
    let animate: Bool
    let expression: MascotArt.Expression

    func makeNSView(context: Context) -> FaceView { FaceView(frame:.zero) }
    func updateNSView(_ view: FaceView, context: Context) {
        view.update(image:image,buddy:buddy,night:night,animate:animate,expression:expression)
    }
}

final class FaceView: NSView {
    private let bodyImage = NSImageView()
    private let eyes = NSImageView()
    private var mode = ""
    private var custom: NSImage?

    override init(frame: NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        for view in [bodyImage,eyes] {
            view.wantsLayer = true
            view.imageScaling = .scaleProportionallyUpOrDown
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        bodyImage.frame = bounds
        eyes.frame = bounds
        // AppKit-backed image layers use a corner anchor by default. Keep the eyelids
        // centered through a scale animation, including on a resized or external display.
        if let layer = eyes.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.anchorPoint = CGPoint(x:0.5,y:0.5)
            layer.position = CGPoint(x:bounds.midX,y:bounds.midY)
            CATransaction.commit()
        }
        bodyImage.layer?.cornerRadius = custom == nil ? 0 : bounds.width * 0.27
    }

    func update(image: NSImage?, buddy: Bool, night: Bool, animate: Bool, expression: MascotArt.Expression) {
        let waiting = expression == .wait
        let state = "\(buddy)-\(night)-\(animate)-\(expression.rawValue)"
        guard custom !== image || mode != state else { return }
        custom = image
        mode = state
        bodyImage.image = image ?? MascotArt.body(buddy:buddy,night:night)
        bodyImage.layer?.masksToBounds = image != nil
        eyes.image = image == nil ? MascotArt.face(buddy:buddy,expression:expression) : nil
        needsLayout = true
        for view in [bodyImage,eyes] { view.layer?.removeAllAnimations() }
        guard animate && expression != .sleep else { return }
        for view in [bodyImage,eyes] {
            let bob = CAKeyframeAnimation(keyPath:"transform.translation.y")
            bob.values = waiting ? [0,2,0,2,0,0,0] : [0,1.2,0,-0.7,0]
            bob.duration = waiting ? 1.5 : 3.8
            bob.timeOffset = buddy ? 1.4 : 0
            bob.repeatCount = .infinity
            bob.calculationMode = .cubic
            view.layer?.add(bob,forKey:"bob")
        }
        guard image == nil else { return }
        let blink = CAKeyframeAnimation(keyPath:"transform.scale.y")
        blink.values = [1,1,0.055,1,1]
        blink.keyTimes = [0,0.70,0.725,0.75,1]
        blink.duration = 3.8
        blink.timeOffset = buddy ? 1.4 : 0
        blink.repeatCount = .infinity
        eyes.layer?.add(blink,forKey:"blink")
        let glance = CAKeyframeAnimation(keyPath:"transform.translation.x")
        glance.values = [0,-0.35,0,0.35,0]
        glance.duration = 3.8
        glance.timeOffset = buddy ? 1.4 : 0
        glance.repeatCount = .infinity
        eyes.layer?.add(glance,forKey:"glance")
    }
}
