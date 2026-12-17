import AppKit
import SwiftUI
import IslandCore

extension Color {
    static let ink = Color(red: 0.052, green: 0.060, blue: 0.072)
    static let jade = Color(red: 0.39, green: 0.93, blue: 0.79)
    static let muted = Color(red: 0.64, green: 0.67, blue: 0.72)
    static let lavender = Color(red: 0.69, green: 0.64, blue: 1)
    static let amber = Color(red: 1, green: 0.76, blue: 0.40)
    static let coral = Color(red: 1, green: 0.48, blue: 0.49)
    static let line = Color.white.opacity(0.095)
}

extension AgentState {
    var color: Color {
        switch self {
        case .working: return .jade
        case .waiting: return .amber
        case .completed: return Color(red: 0.53, green: 0.76, blue: 1)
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

/// Jiavis mark, drawn at the actual display scale.
struct Mark: View {
    var size: CGFloat = 22
    var body: some View {
        Canvas { ctx, rect in
            let s = rect.width / 24
            var j = Path()
            j.move(to: CGPoint(x: 5*s, y: 13*s))
            j.addCurve(to: CGPoint(x: 18*s, y: 13*s), control1: CGPoint(x: 5*s, y: 22*s),
                       control2: CGPoint(x: 18*s, y: 22*s))
            j.addLine(to: CGPoint(x: 18*s, y: 5*s))
            ctx.stroke(j, with: .color(.jade), style: StrokeStyle(lineWidth: 4.2*s, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: 3*s, y: 3*s, width: 5*s, height: 5*s)), with: .color(.white))
        }.frame(width: size, height: size)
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
            Image(systemName: symbol).font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(selected ? tint : (hover ? .white : Color.muted))
                .frame(width: size, height: size)
                .background((selected ? tint : .white).opacity(hover || selected ? 0.1 : 0),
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
            .foregroundStyle(Color.white.opacity(0.84)).padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 19)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 5))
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
