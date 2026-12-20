import AppKit
import SwiftUI
import IslandCore

enum IslandTheme: String, CaseIterable {
    case system = "跟随系统", light = "浅色", dark = "深色"

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named:.aqua)
        case .dark: return NSAppearance(named:.darkAqua)
        }
    }
}

extension Color {
    static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor:NSColor(name:nil) { appearance in
            let rgb = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed:CGFloat(rgb >> 16)/255, green:CGFloat((rgb >> 8) & 255)/255,
                           blue:CGFloat(rgb & 255)/255, alpha:1)
        })
    }

    static let ink = adaptive(0xF5F6FA, 0x101117)
    static let surface = adaptive(0xFFFFFF, 0x1C1E26)
    static let letters = adaptive(0x191C2A, 0xF7F8FC)
    static let jade = adaptive(0x007461, 0x63EDCA)
    static let muted = adaptive(0x616775, 0xACB1BF)
    static let lavender = adaptive(0x5F50B5, 0xB7AAFF)
    static let amber = adaptive(0xAB540B, 0xFFBD6B)
    static let coral = adaptive(0xC13B47, 0xFF858F)
    static let ocean = adaptive(0x1464C0, 0x87C4FF)
    static let line = letters.opacity(0.11)
    static let wash = letters.opacity(0.065)
}

extension AgentState {
    var color: Color {
        switch self {
        case .working: return .jade
        case .waiting: return .amber
        case .completed: return .ocean
        case .failed: return .coral
        case .idle: return .muted
        }
    }
    var symbol: String {
        switch self {
        case .working: return "waveform"
        case .waiting: return "hand.raised.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .idle: return "moon.fill"
        }
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var selected = false
    var size: CGFloat = 27
    var tint: Color = .jade
    var action: () -> Void
    @State private var hover = false

    init(_ symbol: String, _ label: String, selected: Bool = false, size: CGFloat = 27,
         tint: Color = .jade, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.selected = selected
        self.size = size
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).symbolRenderingMode(.monochrome).font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(selected ? tint : (hover ? Color.letters : Color.muted))
                .frame(width: size, height: size)
                .background((selected ? tint : Color.letters).opacity(hover || selected ? 0.1 : 0),
                            in: RoundedRectangle(cornerRadius: size * 0.29))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(label).accessibilityLabel(label)
    }
}

struct KeyHint: View {
    let label: String
    init(_ label: String) { self.label = label }
    var body: some View {
        Text(label).font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(Color.letters.opacity(0.84)).padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 19)
            .background(Color.letters.opacity(0.065), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.line))
    }
}

struct TargetIcon: View {
    let target: LinkTarget
    var size: CGFloat
    var body: some View {
        if target.kind == .website {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.38, green: 0.69, blue: 1),
                                                    Color(red: 0.32, green: 0.32, blue: 0.86)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "globe").font(.system(size: size * 0.52, weight: .medium)).foregroundStyle(.white)
            }.frame(width: size * 0.86, height: size * 0.86).frame(width: size, height: size)
        } else {
            Image(nsImage: IconCache.icon(at: target.location))
                .resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: size, height: size)
        }
    }
}

enum IconCache {
    private static let images = NSCache<NSURL, NSImage>()
    static func icon(at url: URL) -> NSImage {
        if let cached = images.object(forKey: url as NSURL) { return cached }
        let value = NSWorkspace.shared.icon(forFile: url.path)
        value.size = NSSize(width: 64, height: 64)
        images.countLimit = 256
        images.setObject(value, forKey: url as NSURL)
        return value
    }
}

final class ActionItem: NSMenuItem {
    private let handler: () -> Void
    init(_ label: String, symbol: String? = nil, key: String = "", action: @escaping () -> Void) {
        self.handler = action
        super.init(title: label, action: #selector(run), keyEquivalent: key)
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

func activate() {
    if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
}

func showError(_ error: Error) {
    activate()
    let alert = NSAlert()
    alert.messageText = "操作未完成"
    alert.informativeText = error.localizedDescription
    alert.addButton(withTitle: "好")
    alert.runModal()
}

func openTarget(_ target: LinkTarget) throws {
    guard let url = target.resolve(), NSWorkspace.shared.open(url) else { throw ShortcutError.missing }
}

extension NSScreen {
    static var atPointer: NSScreen? {
        screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? main
    }
}
