import AppKit
import IslandCore
import UniformTypeIdentifiers

final class AddressPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(_ bar: FinderBar) {
        super.init(contentRect:bar.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        level = .floating
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary,.transient,.ignoresCycle]
        isReleasedWhenClosed = false
        contentView = bar
    }
    func place(_ target: CGRect) {
        guard frame != target else { return }
        if frame.size == target.size { setFrameOrigin(target.origin) }
        else { setFrame(target,display:true) }
    }

    override func resignKey() {
        super.resignKey()
        (contentView as? FinderBar)?.cancel()
    }

    // The nonactivating panel has no app menu of its own.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let field = firstResponder as? NSTextView {
            switch event.charactersIgnoringModifiers {
            case "v": field.pasteAsPlainText(nil)
            case "x": field.cut(nil)
            case "c": field.copy(nil)
            case "a": field.selectAll(nil)
            case "z": field.undoManager?.undo()
            default: return super.performKeyEquivalent(with:event)
            }
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
}

private final class PathButton: NSButton {
    var alternate: (() -> Void)?
    private var hover: NSTrackingArea?
    private var inside = false { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],owner:self)
        addTrackingArea(area)
        hover = area
    }
    override func mouseEntered(with event: NSEvent) { inside = true }
    override func mouseExited(with event: NSEvent) { inside = false }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        inside = false
        super.viewWillMove(toWindow:newWindow)
    }
    override func draw(_ dirtyRect: NSRect) {
        if inside || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.075).setFill()
            NSBezierPath(roundedRect:bounds,xRadius:7,yRadius:7).fill()
        }
        super.draw(dirtyRect)
    }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.pointingHand) }
    override func rightMouseDown(with event: NSEvent) { alternate?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FinderBar: NSView, NSTextFieldDelegate {
    private static func ink(_ alpha: CGFloat) -> NSColor {
        // Resolve alpha in the drawing appearance, including when an existing
        // panel changes appearance without rebuilding its buttons.
        NSColor(name:nil) { appearance in
            let dark = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
            return (dark ? NSColor.white : .black).withAlphaComponent(alpha)
        }
    }
    private static let pathInk = ink(1)
    private static let actionInk = ink(0.70)
    private static let separatorInk = ink(0.38)
    static let folderIcon = NSWorkspace.shared.icon(for:.folder)
    var navigate: ((URL) -> Void)?
    var newFiles: ((URL) -> NSMenu?)? {
        didSet { newButton.isHidden = newFiles == nil; rebuild() }
    }
    var openSettings: () -> Void = {}
    var inToolbar = false { didSet { if oldValue != inToolbar { updateAppearance(); rebuild() } } }
    private(set) var folder: URL?
    private let pasteboard: NSPasteboard
    private let root: URL?
    private func levels(_ folder: URL) -> [URL] {
        let all = FinderPath.levels(folder)
        guard let root, let start = all.firstIndex(where:{ $0.path == root.path }) else { return all }
        return Array(all[start...])
    }
    private let entry = NSTextField()
    private let copyButton = PathButton()
    private let newButton = PathButton()
    private let settingsButton = PathButton()
    private let icon = NSImageView()
    private var crumbs = [NSView]()
    private var overflow = [URL]()
    private var resetIcon: DispatchWorkItem?
    private var lastWidth: CGFloat = 0
    var editing: Bool { !entry.isHidden }

    init(pasteboard: NSPasteboard = .general, root: URL? = nil) {
        self.root = root
        self.pasteboard = pasteboard
        super.init(frame:CGRect(x:0,y:0,width:690,height:FinderGeometry.height))
        wantsLayer = true
        icon.image = Self.folderIcon
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        addSubview(icon)
        entry.isBordered = false
        entry.drawsBackground = false
        entry.focusRingType = .none
        entry.font = .systemFont(ofSize:13)
        entry.delegate = self
        entry.isHidden = true
        entry.usesSingleLineMode = true
        entry.setAccessibilityLabel("输入文件夹路径")
        addSubview(entry)
        copyButton.isBordered = false
        copyButton.title = ""
        copyButton.toolTip = "复制当前完整路径"
        copyButton.setAccessibilityLabel("复制当前完整路径")
        copyButton.target = self
        copyButton.action = #selector(copyCurrent)
        addSubview(copyButton)
        newButton.isBordered = false
        newButton.title = ""
        newButton.image = NSImage(systemSymbolName:"doc.badge.plus",accessibilityDescription:nil)
        newButton.contentTintColor = Self.actionInk
        newButton.toolTip = "在当前目录新建文件"
        newButton.setAccessibilityLabel("新建文件")
        newButton.target = self
        newButton.action = #selector(showTemplates)
        newButton.alternate = { [weak self] in self?.showTemplates() }
        newButton.isHidden = true
        addSubview(newButton)
        settingsButton.isBordered = false
        settingsButton.title = ""
        settingsButton.image = NSImage(systemSymbolName:"gearshape",accessibilityDescription:nil)
        settingsButton.contentTintColor = Self.actionInk
        settingsButton.toolTip = "访达增强设置与开关"
        settingsButton.setAccessibilityLabel("访达增强设置与开关")
        settingsButton.setAccessibilityIdentifier("finderSettings")
        settingsButton.target = self
        settingsButton.action = #selector(settings)
        addSubview(settingsButton)
        updateAppearance()
        symbol("doc.on.doc")
    }

    required init?(coder: NSCoder) { nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateAppearance()
    }
    private func updateAppearance() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let pixel = 1 / max(1,window?.backingScaleFactor ?? 2)
        let inset: CGFloat = editing ? 0.75 : (contrast ? 0.5 : pixel/2)
        let r = bounds.insetBy(dx:inset,dy:inset)
        let shape: NSBezierPath
        if inToolbar {
            shape = NSBezierPath(roundedRect:r,xRadius:9,yRadius:9)
        } else {
            // Join the Finder edge like a tab. Never draw on top of Finder.
            let l = r.minX, b = r.minY, t = r.maxY, h = r.maxX
            shape = NSBezierPath()
            shape.move(to:NSPoint(x:l,y:b))
            shape.curve(to:NSPoint(x:l+6,y:b+6),controlPoint1:NSPoint(x:l+4,y:b),controlPoint2:NSPoint(x:l+6,y:b+2))
            shape.line(to:NSPoint(x:l+6,y:t-12))
            shape.curve(to:NSPoint(x:l+18,y:t),controlPoint1:NSPoint(x:l+6,y:t-4),controlPoint2:NSPoint(x:l+10,y:t))
            shape.line(to:NSPoint(x:h-18,y:t))
            shape.curve(to:NSPoint(x:h-6,y:t-12),controlPoint1:NSPoint(x:h-10,y:t),controlPoint2:NSPoint(x:h-6,y:t-4))
            shape.line(to:NSPoint(x:h-6,y:b+6))
            shape.curve(to:NSPoint(x:h,y:b),controlPoint1:NSPoint(x:h-6,y:b+2),controlPoint2:NSPoint(x:h-4,y:b))
            shape.close()
        }
        // This panel inherits macOS, not the workbench's per-window appearance.
        let dark = effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        (dark ? NSColor(white:0.14,alpha:1) : NSColor.white).setFill()
        shape.fill()
        let edge = (dark ? NSColor.white : NSColor.black).withAlphaComponent(dark ? 0.20 : 0.26)
        (editing ? NSColor.keyboardFocusIndicatorColor : (contrast ? NSColor.secondaryLabelColor : edge)).setStroke()
        shape.lineWidth = inset*2
        shape.stroke()
    }
    @objc private func settings() { cancel(); openSettings() }
    @objc private func showTemplates() {
        cancel()
        guard let folder, let menu = newFiles?(folder) else { flash("lock.fill",good:false); return }
        menu.popUp(positioning:nil,at:NSPoint(x:newButton.frame.minX,y:-2),in:self)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard !editing, let folder else { return nil }
        return newFiles?(folder)
    }
    override func resetCursorRects() {
        addCursorRect(CGRect(x:30,y:2,width:max(0,bounds.width-95-extraWidth),height:28),cursor:.iBeam)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { edit() }

    func display(_ url: URL) {
        guard url != folder || bounds.width != lastWidth else { return }
        if folder != url { cancel() }
        folder = url
        rebuild()
    }

    override func layout() {
        super.layout()
        if bounds.width != lastWidth { rebuild() }
    }
    private var extraWidth: CGFloat { newButton.isHidden ? 0 : 29 }
    private func rebuild() {
        lastWidth = bounds.width
        icon.frame = CGRect(x:inToolbar ? 10 : 14,y:6,width:20,height:20)
        entry.frame = CGRect(x:38,y:7,width:max(40,bounds.width-108-extraWidth),height:18)
        newButton.frame = CGRect(x:bounds.width-94,y:3,width:27,height:26)
        copyButton.frame = CGRect(x:bounds.width-65,y:3,width:27,height:26)
        settingsButton.frame = CGRect(x:bounds.width-36,y:3,width:27,height:26)
        guard let folder else { return }
        crumbs.forEach { $0.removeFromSuperview() }
        crumbs.removeAll()
        overflow.removeAll()
        let paths = levels(folder)
        let titles = paths.map { $0.path == "/" ? "Mac" : $0.lastPathComponent }
        let font = NSFont.systemFont(ofSize:12.5)
        let currentFont = NSFont.systemFont(ofSize:12.5,weight:.semibold)
        let budget = max(96,bounds.width-109-extraWidth)
        let cap = min(174,(budget-38)/2)
        let widths = titles.map { min(cap,ceil(($0 as NSString).size(withAttributes:[.font:currentFont]).width)+25) }
        let visible = FinderPath.visibleLevels(widths:widths,available:budget)
        var x = icon.frame.maxX
        for (index,part) in visible.enumerated() {
            let last = index == visible.count-1
            let space = part.map { widths[$0] } ?? 38
            let button = PathButton(frame:CGRect(x:x,y:3,width:space-10,height:26))
            button.isBordered = false
            button.font = last ? currentFont : font
            button.contentTintColor = Self.pathInk
            button.cell?.lineBreakMode = .byTruncatingMiddle
            button.target = self
            button.title = part.map { titles[$0] } ?? "•••"
            if let part {
                let path = paths[part]
                button.tag = part
                button.setAccessibilityLabel(last ? "编辑当前路径，" + titles[part] : "前往 " + titles[part])
                button.toolTip = path.path + "\n右键复制路径"
                button.alternate = { [weak self] in self?.copyPath(path) }
                button.action = #selector(jump(_:))
            } else {
                overflow = Array(paths.prefix(paths.count-visible.count+1))
                button.toolTip = "显示折叠的目录"
                button.setAccessibilityLabel("显示折叠的目录")
                button.action = #selector(more(_:))
            }
            crumbs.append(button)
            if !last {
                let arrow = NSImageView(frame:CGRect(x:x+space-9,y:11,width:8,height:10))
                arrow.image = NSImage(systemSymbolName:"chevron.right",accessibilityDescription:nil)
                arrow.contentTintColor = Self.separatorInk
                arrow.setAccessibilityElement(false)
                crumbs.append(arrow)
            }
            x += space
        }
        for v in crumbs { v.isHidden = editing; addSubview(v) }
    }
    @objc private func jump(_ sender: NSButton) {
        guard let folder else { return }
        let levels = levels(folder)
        guard levels.indices.contains(sender.tag) else { return }
        if sender.tag == levels.count-1 { edit() }
        else { navigate?(levels[sender.tag]) }
    }
    @objc private func more(_ sender: NSButton) {
        let menu = NSMenu()
        for url in overflow {
            let action = NSMenuItem(title:url.path,action:#selector(choose(_:)),keyEquivalent:"")
            action.representedObject = url
            action.target = self
            menu.addItem(action)
        }
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:-4),in:sender)
    }
    @objc private func choose(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { navigate?(url) }
    }
    @objc private func copyCurrent() { if let folder { copyPath(folder) } }
    private func copyPath(_ url: URL) {
        pasteboard.clearContents()
        pasteboard.setString(url.path,forType:.string)
        flash("checkmark",good:true)
    }
    func flash(_ name: String, good: Bool) {
        resetIcon?.cancel()
        symbol(name)
        copyButton.contentTintColor = good ? .systemGreen : .systemOrange
        let work = DispatchWorkItem { [weak self] in self?.symbol("doc.on.doc") }
        resetIcon = work
        DispatchQueue.main.asyncAfter(deadline:.now()+1.4,execute:work)
    }
    private func symbol(_ name: String) {
        copyButton.image = NSImage(systemSymbolName:name,accessibilityDescription:nil)
        copyButton.contentTintColor = Self.actionInk
    }
    func edit() {
        guard let folder, !editing else { return }
        entry.stringValue = folder.path
        entry.textColor = Self.pathInk
        entry.isHidden = false
        updateAppearance()
        crumbs.forEach { $0.isHidden = true }
        window?.makeKey()
        window?.makeFirstResponder(entry)
        entry.selectText(nil)
    }
    func cancel() {
        guard editing else { return }
        entry.isHidden = true
        updateAppearance()
        crumbs.forEach { $0.isHidden = false }
        window?.makeFirstResponder(nil)
        if window?.isKeyWindow == true { window?.resignKey() }
    }
    func controlTextDidChange(_ obj: Notification) { entry.textColor = Self.pathInk }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancel(); return true }
        guard commandSelector == #selector(NSResponder.insertNewline(_:)), let folder else { return false }
        guard let dest = FinderPath.resolve(entry.stringValue,from:folder) else {
            entry.textColor = .systemRed
            flash("exclamationmark.circle",good:false)
            return true
        }
        cancel()
        navigate?(dest)
        return true
    }
}

#if DEBUG
extension FinderBar {
    static func exercise(in root: URL) throws {
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        let bar = FinderBar(pasteboard:paste)
        let folder = root.appendingPathComponent("Path Fixture",isDirectory:true)
        try LocalData.ensure(folder)
        bar.display(folder)
        let buttons = bar.crumbs.compactMap { $0 as? PathButton }
        precondition(buttons.count >= 2)
        for theme in [NSAppearance.Name.darkAqua, .aqua] {
            let host = NSView(frame:bar.frame)
            host.appearance = NSAppearance(named:theme)
            host.addSubview(bar)
            precondition(bar.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == theme)
            bar.effectiveAppearance.performAsCurrentDrawingAppearance {
                let ink = Self.pathInk.usingColorSpace(.sRGB)!
                precondition(theme == .darkAqua ? ink.redComponent > 0.98 : ink.redComponent < 0.02)
            }
            precondition(buttons.allSatisfy { $0.contentTintColor == Self.pathInk })
            bar.removeFromSuperview()
        }
        let parent = buttons[buttons.count-2]
        var requested: URL?
        bar.navigate = { requested = $0 }
        parent.performClick(nil)
        precondition(requested?.path == root.standardizedFileURL.path)
        parent.alternate?()
        precondition(paste.string(forType:.string) == root.standardizedFileURL.path)
        bar.copyButton.performClick(nil)
        precondition(paste.string(forType:.string) == folder.path)
        let editor = NSTextView()
        func end(_ selector: Selector) { precondition(bar.control(bar.entry,textView:editor,doCommandBy:selector)) }
        requested = nil
        bar.edit()
        precondition(bar.editing && bar.entry.stringValue == folder.path)
        precondition(bar.entry.textColor == Self.pathInk)
        bar.entry.stringValue = "not-a-real-folder"
        end(#selector(NSResponder.insertNewline(_:)))
        precondition(bar.editing && requested == nil)
        bar.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification))
        precondition(bar.entry.textColor == Self.pathInk)
        end(#selector(NSResponder.cancelOperation(_:)))
        precondition(!bar.editing && requested == nil)
        bar.edit()
        bar.entry.stringValue = ".."
        end(#selector(NSResponder.insertNewline(_:)))
        precondition(!bar.editing && requested?.path == root.standardizedFileURL.path)
        bar.setFrameSize(NSSize(width:FinderGeometry.minimum,height:FinderGeometry.height))
        bar.display(folder)
        precondition(!bar.overflow.isEmpty)
        precondition(bar.crumbs.allSatisfy { $0.frame.maxX <= bar.copyButton.frame.minX })
        precondition(bar.settingsButton.frame.minX >= bar.copyButton.frame.maxX && bar.bounds.contains(bar.settingsButton.frame))
        var openings = 0
        bar.openSettings = { openings += 1 }
        let current = bar.crumbs.compactMap { $0 as? PathButton }.last!
        current.performClick(nil)
        precondition(bar.editing && bar.entry.stringValue == folder.path)
        precondition(bar.entry.frame.maxX <= bar.copyButton.frame.minX)
        bar.settingsButton.performClick(nil)
        precondition(openings == 1 && !bar.editing)
        bar.inToolbar = true
        precondition(bar.crumbs.allSatisfy { $0.frame.maxX <= bar.copyButton.frame.minX })
        bar.newFiles = { _ in NSMenu(title:"新建文件") }
        precondition(!bar.newButton.isHidden && bar.newButton.frame.maxX < bar.copyButton.frame.minX)
        precondition(bar.crumbs.allSatisfy { $0.frame.maxX <= bar.newButton.frame.minX })
        precondition(bar.entry.frame.maxX <= bar.newButton.frame.minX)
        bar.newFiles = nil
        precondition(bar.newButton.isHidden)
        print("✓ Finder · path clicks, copy, invalid destination, Esc, Return, overflow and narrow settings access")
    }
}
#endif
