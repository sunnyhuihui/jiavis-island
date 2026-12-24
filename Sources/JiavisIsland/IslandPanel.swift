import AppKit
import SwiftUI

private final class WorkbenchWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class IslandPanel {
    private let panel: NSPanel
    let model: IslandModel
    private var hoverTask: DispatchWorkItem?
    private var collapseTask: DispatchWorkItem?
    private var dismiss: Any?
    private var displayObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var lastFrame = NSRect.zero

    init(_ model: IslandModel) {
        self.model = model
        panel = WorkbenchWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        model.style(panel)
        panel.title = "jiavis-island · 刘海工作台"
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = IslandHost(rootView: IslandView(model: model))
        host.sizingOptions = []
        host.wantsLayer = true
        panel.contentView = host
        host.crossing = { [weak self] inside in self?.changed(inside: inside) }
        model.show = { [weak self] tab, pin in self?.expand(tab, locked: pin) }
        model.close = { [weak self] in self?.collapse() }
        model.resize = { [weak self] in self?.position() }
        displayObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in self?.position() }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in self?.position(); self?.model.refresh() }
        position()
    }

    private var screen: NSScreen? {
        if model.screenChoice == "main" { return NSScreen.screens.first }
        if let match = NSScreen.screens.first(where: { $0.islandID == model.screenChoice }) { return match }
        return NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first
    }

    private func position() {
        if model.hidePanel {
            hoverTask?.cancel()
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        guard let screen else { return }
        defer { if !panel.isVisible { panel.orderFrontRegardless() } }
        let left = screen.auxiliaryTopLeftArea?.maxX ?? screen.frame.midX
        let right = screen.auxiliaryTopRightArea?.minX ?? screen.frame.midX
        let notch = max(0, right - left)
        let padding: CGFloat = notch > 0 ? min(220, notch + 8) : (model.expanded || model.toast != nil || model.introduction != nil ? 150 : 14)
        let height = max(25, screen.safeAreaInsets.top)
        if model.cutout != padding { model.cutout = padding }
        if model.top != height { model.top = height }
        model.availableHeight = max(300,screen.frame.height - 12)
        let center = (left + right) / 2
        let frame = NSRect(x: round(center - model.width / 2), y: screen.frame.maxY - model.height,
                           width: model.width, height: model.height)
        guard !frame.equalTo(lastFrame) || !panel.frame.equalTo(frame) else { return }
        let old = lastFrame
        lastFrame = frame
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
        guard let layer = panel.contentView?.layer else { return }
        layer.mask = nil
        guard frame.height > old.height, old.height > 0, old.maxY == frame.maxY,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let mask = CAShapeLayer()
        mask.frame = layer.bounds
        let initial = CGRect(x: (frame.width - old.width) / 2,
                             y: layer.isGeometryFlipped ? 0 : frame.height - old.height,
                             width: old.width, height: old.height)
        mask.path = CGPath(roundedRect: layer.bounds, cornerWidth: 1, cornerHeight: 1, transform: nil)
        layer.mask = mask
        let reveal = CABasicAnimation(keyPath: "path")
        reveal.fromValue = CGPath(roundedRect: initial, cornerWidth: 12, cornerHeight: 12, transform: nil)
        reveal.toValue = mask.path
        reveal.duration = 0.19
        reveal.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 0.84, 0.26, 1)
        mask.add(reveal, forKey: "unfold")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak layer] in
            if layer?.mask === mask { layer?.mask = nil }
        }
    }

    private func changed(inside: Bool) {
        collapseTask?.cancel()
        hoverTask?.cancel()
        if inside {
            guard model.hover, model.toast == nil, !model.expanded else { return }
            let task = DispatchWorkItem { [weak self] in
                guard let self, self.panel.isVisible, self.panel.frame.contains(NSEvent.mouseLocation), !self.model.expanded else { return }
                let side = NSEvent.mouseLocation.x > self.panel.frame.midX + self.model.cutout / 2
                self.expand(side ? .shelf : .activity, locked: false)
            }
            hoverTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: task)
        } else if model.expanded && !model.locked {
            let task = DispatchWorkItem { [weak self] in
                guard let self, !self.model.busy, !self.model.locked, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.collapse()
            }
            collapseTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: task)
        }
    }

    func expand(_ tab: Tab, locked: Bool) {
        hoverTask?.cancel()
        collapseTask?.cancel()
        model.introduction = nil
        model.toast = nil
        model.tab = tab
        model.locked = locked
        model.expanded = true
        position()
        panel.orderFrontRegardless()
        if dismiss == nil {
            dismiss = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                guard let self, !self.model.busy, !self.model.locked, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.collapse()
            }
        }
    }

    func collapse() {
        hoverTask?.cancel()
        collapseTask?.cancel()
        model.locked = false
        model.expanded = false
        model.closeHistory()
        model.closeDetail()
        model.introduction = nil
        model.toast = nil
        model.error = nil
        position()
        if let dismiss { NSEvent.removeMonitor(dismiss); self.dismiss = nil }
    }
}

extension NSScreen {
    var islandID: String { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? localizedName }
}

private final class IslandHost: NSHostingView<IslandView> {
    var crossing: (Bool) -> Void = { _ in }
    private var tracker: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracker { removeTrackingArea(tracker) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracker = area
    }
    override func mouseEntered(with event: NSEvent) { crossing(true) }
    override func mouseExited(with event: NSEvent) { crossing(false) }
}
