import AppKit
import Quartz

/// A separate key panel keeps the notch nonactivating while Quick Look handles the file.
final class QuickPreview: NSObject, NSWindowDelegate {
    var styleWindow: (NSWindow) -> Void = { _ in }
    private var window: PreviewPanel?
    private var content: QLPreviewView?

    func show(_ url: URL) {
        close()
        let area = (NSScreen.atPointer ?? NSScreen.main)?.visibleFrame ?? .zero
        let size = NSSize(width: min(780, area.width * 0.7), height: min(580, area.height * 0.7))
        let panel = PreviewPanel(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.titled, .closable, .resizable, .utilityWindow],
                                 backing: .buffered, defer: false)
        styleWindow(panel)
        panel.isReleasedWhenClosed = false
        panel.title = url.lastPathComponent
        panel.delegate = self
        panel.minSize = NSSize(width: 300, height: 200)
        panel.level = NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        guard let view = QLPreviewView(frame: NSRect(origin: .zero, size: size), style: .normal) else { return }
        panel.contentView = view
        view.autoresizingMask = [.width, .height]
        view.previewItem = url as NSURL
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.midY - panel.frame.height / 2))
        content = view
        window = panel
        activate()
        panel.makeKeyAndOrderFront(nil)
    }

    private func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        content?.close()
        content = nil
        window = nil
    }
}

private final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 53 { close() }
        else { super.keyDown(with: event) }
    }
}
