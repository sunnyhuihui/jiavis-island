import AppKit
import ApplicationServices
import IslandCore
import QuartzCore

private extension AXUIElement {
    // One IPC round trip per element. Finder can be busy during a live resize,
    // and separate position/size reads may describe two different frames.
    func geometry(top: CGFloat, window: Bool = false) -> (frame:CGRect, document:String?)? {
        var keys = [kAXPositionAttribute,kAXSizeAttribute]
        if window { keys += [kAXSubroleAttribute,kAXMinimizedAttribute,kAXDocumentAttribute] }
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self,keys as CFArray,[],&values) == .success,
              let items = values as? [AnyObject], items.count == keys.count,
              !window || (items[2] as? String == kAXStandardWindowSubrole && items[3] as? Bool != true),
              CFGetTypeID(items[0]) == AXValueGetTypeID(), CFGetTypeID(items[1]) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(items[0] as! AXValue,.cgPoint,&p), AXValueGetValue(items[1] as! AXValue,.cgSize,&s),
              p.x.isFinite, p.y.isFinite, s.width > 0, s.height > 0 else { return nil }
        return (FinderGeometry.cocoa(CGRect(origin:p,size:s),primaryTop:top),window ? items[4] as? String : nil)
    }
}

/// Match the focused AX window once. A file drag, a second Finder window
/// or a desktop surface must never redirect the strip to the mouse.
struct FinderSurface {
    let pid: pid_t
    let id: CGWindowID

    private static func bounds(_ row: [String:Any], owner: pid_t, top: CGFloat) -> CGRect? {
        guard row[kCGWindowOwnerPID as String] as? pid_t == owner,
              row[kCGWindowLayer as String] as? Int == 0,
              row[kCGWindowIsOnscreen as String] as? Bool == true,
              let data = row[kCGWindowBounds as String] as? [String:Any],
              let rect = CGRect(dictionaryRepresentation:data as CFDictionary)
        else { return nil }
        return FinderGeometry.cocoa(rect,primaryTop:top)
    }

    static func match(pid: pid_t, window: CGRect, top: CGFloat) -> Self? {
        dispatchPrecondition(condition:.onQueue(.main))
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String:Any]] else { return nil }
        for row in rows {
            guard let rect = bounds(row,owner:pid,top:top),
                  abs(rect.minX-window.minX) <= 1, abs(rect.minY-window.minY) <= 1,
                  abs(rect.width-window.width) <= 1, abs(rect.height-window.height) <= 1,
                  let id = row[kCGWindowNumber as String] as? CGWindowID else { continue }
            return Self(pid:pid,id:id)
        }
        return nil
    }

    func read(top: CGFloat) -> CGRect? {
        // Never race a window-list read against AppKit committing the panel
        // on the same WindowServer connection. Both can stall for ~500 ms.
        dispatchPrecondition(condition:.onQueue(.main))
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow,id) as? [[String:Any]],
              let row = rows.first, row[kCGWindowNumber as String] as? CGWindowID == id else { return nil }
        return Self.bounds(row,owner:pid,top:top)
    }
}

/// Only alive during a drag. Use a screen link so the clock keeps running
/// when the strip has to hide at a display edge. The link retains its
/// target, so keep that target separate from the owner of the link.
final class FinderFrameClock {
    private final class Target {
        let frame: () -> Void
        init(_ frame: @escaping () -> Void) { self.frame = frame }
        @objc func tick(_ sender: AnyObject) { frame() }
    }

    let screen: NSScreen
    private let invalidate: () -> Void

    init(on screen: NSScreen, frame: @escaping () -> Void) {
        self.screen = screen
        let fps = screen.maximumFramesPerSecond > 0 ? screen.maximumFramesPerSecond : 60
        if #available(macOS 14, *) {
            let link = screen.displayLink(target:Target(frame),selector:#selector(Target.tick(_:)))
            let rate = Float(fps)
            link.preferredFrameRateRange = CAFrameRateRange(minimum:rate,maximum:rate,preferred:rate)
            link.add(to:.main,forMode:.common)
            invalidate = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval:1/Double(fps),repeats:true) { _ in frame() }
            RunLoop.main.add(timer,forMode:.common)
            invalidate = { timer.invalidate() }
        }
    }

    deinit { invalidate() }
}

final class FinderFollower {
    private let bar = FinderBar()
    var newFiles: ((URL) -> NSMenu?)? {
        didSet {
            revision &+= 1
            bar.newFiles = newFiles
        }
    }
    var openSettings: () -> Void {
        get { bar.openSettings }
        set { bar.openSettings = newValue }
    }
    private lazy var panel = AddressPanel(bar)
    #if DEBUG
    var visibleBar: FinderBar? { panel.isVisible && !navigating ? bar : nil }
    #endif
    private let queue = DispatchQueue(label:"app.jiavis.finder.navigation",qos:.userInitiated)
    private var ax: AXObserver?
    private var registration: Task<Void,Never>?
    private var pid: pid_t?
    private var app: AXUIElement?
    private var pointer: Any?
    private var workspace = [NSObjectProtocol]()
    private var monitors: NSObjectProtocol?
    private var pending: DispatchWorkItem?
    private var afterTransition: DispatchWorkItem?
    private var surface: FinderSurface?
    private var windowFrame: CGRect?
    private var clock: FinderFrameClock?
    private var drag: FinderDrag?
    private var contentPress = false
    private var motionScreens = [CGRect]()
    private var tracking: Bool { clock != nil }
    private var window: AXUIElement?
    private var revision = 0
    private var navigating = false
    private var noRoom = false
    private(set) var enabled = false
    private var reading: Task<Void,Never>?
    private var changedDuringRequest = false
    var automation = false {
        didSet { if automation != oldValue && enabled && pid != nil { schedule() } }
    }
    var notice: (String) -> Void = { _ in }

    init() { bar.navigate = { [weak self] in self?.jump($0) } }

    func apply(_ enabled: Bool) {
        guard enabled != self.enabled else { if enabled { focus() }; return }
        self.enabled = enabled
        let wc = NSWorkspace.shared.notificationCenter
        if !enabled {
            for token in workspace { wc.removeObserver(token) }
            workspace.removeAll()
            if let monitors { NotificationCenter.default.removeObserver(monitors) }
            monitors = nil
            detach()
            return
        }
        for name in [NSWorkspace.didActivateApplicationNotification,NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didWakeNotification,NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification] {
            workspace.append(wc.addObserver(forName:name,object:nil,queue:.main) { [weak self] event in
                if event.name == NSWorkspace.screensDidSleepNotification || event.name == NSWorkspace.sessionDidResignActiveNotification {
                    self?.detach()
                    return
                }
                if event.name == NSWorkspace.activeSpaceDidChangeNotification { self?.hide() }
                self?.focus()
            })
        }
        monitors = NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,
                                                          object:nil,queue:.main) { [weak self] _ in
            self?.endMotion()
            self?.schedule()
        }
        focus()
    }

    private func hide() {
        revision &+= 1
        if panel.isVisible { bar.cancel(); panel.orderOut(nil) }
        endMotion()
        surface = nil
        windowFrame = nil
        window = nil
    }

    private func detach() {
        pending?.cancel()
        pending = nil
        afterTransition?.cancel()
        afterTransition = nil
        changedDuringRequest = false
        reading?.cancel()
        reading = nil
        registration?.cancel()
        registration = nil
        if let pointer { NSEvent.removeMonitor(pointer) }
        if let ax { CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(ax),.commonModes) }
        pointer = nil
        ax = nil
        pid = nil
        app = nil
        hide()
    }

    private func focus() {
        guard enabled, let active = NSWorkspace.shared.frontmostApplication,
              active.bundleIdentifier == FinderNavigation.bundleID, AXIsProcessTrusted() else { detach(); return }
        if pid == active.processIdentifier { schedule(); checkAfterTransition(); return }
        detach()
        pid = active.processIdentifier
        let finder = AXUIElementCreateApplication(active.processIdentifier)
        AXUIElementSetMessagingTimeout(finder,0.18)
        app = finder
        observe(active.processIdentifier)
        // Some Finder versions send the AX move event only at the end of a drag.
        // Coalesce pointer events only while Finder is frontmost. No idle timer.
        pointer = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.leftMouseDragged,.leftMouseUp]) { [weak self] event in
            guard let self else { return }
            if event.type == .leftMouseDown {
                self.endMotion()
                if let frame = self.windowFrame, self.panel.isVisible {
                    // The live pointer may have moved several frames by the
                    // time this monitor receives the original mouse-down.
                    let point: CGPoint
                    if let p = event.cgEvent?.location, let top = NSScreen.screens.first?.frame.maxY {
                        point = CGPoint(x:p.x,y:top-p.y)
                    } else { point = NSEvent.mouseLocation }
                    self.drag = FinderDrag(window:frame,pointer:point)
                    // Moving files or selecting rows does not need a frame
                    // clock. An actual AX move/resize can still start it.
                    self.contentPress = self.drag == nil && frame.insetBy(dx:10,dy:10).contains(point)
                }
            } else if event.type == .leftMouseDragged {
                if !self.contentPress && !self.trackMotion() { self.schedule(immediate:true) }
            } else {
                self.finishMotion()
            }
        }
        schedule()
        checkAfterTransition()
    }

    // Notification registration is synchronous IPC. While the Dock is
    // restoring a window it can take much longer than the first frame.
    private func observe(_ target: pid_t) {
        let callback: AXObserverCallback = { _, _, event, data in
            guard let data else { return }
            let follower = Unmanaged<FinderFollower>.fromOpaque(data).takeUnretainedValue()
            if (event as String == kAXWindowMovedNotification || event as String == kAXWindowResizedNotification),
               NSEvent.pressedMouseButtons & 1 != 0, follower.trackMotion() { return }
            follower.schedule()
            if event as String == kAXWindowDeminiaturizedNotification || event as String == kAXWindowCreatedNotification {
                follower.checkAfterTransition()
            }
        }
        registration = Task.detached(priority:.userInitiated) { [weak self] in
            var result: AXObserver?
            guard let self, !Task.isCancelled, AXObserverCreate(target,callback,&result) == .success,
                  let observer = result else { return }
            let finder = AXUIElementCreateApplication(target)
            let context = Unmanaged.passUnretained(self).toOpaque()
            // A minimised Finder window can be visible for several seconds
            // before AX resumes. Let the first subscription wait off the UI
            // thread instead of timing out the entire observer during resume.
            AXUIElementSetMessagingTimeout(finder,8)
            AXObserverAddNotification(observer,finder,kAXFocusedWindowChangedNotification as CFString,context)
            AXUIElementSetMessagingTimeout(finder,0.18)
            for name in [kAXMainWindowChangedNotification,
                         kAXWindowCreatedNotification,kAXWindowMovedNotification,kAXWindowResizedNotification,
                         kAXWindowMiniaturizedNotification,kAXWindowDeminiaturizedNotification,
                         kAXUIElementDestroyedNotification,kAXTitleChangedNotification,
                         kAXFocusedUIElementChangedNotification,kAXSelectedChildrenChangedNotification] {
                guard !Task.isCancelled else { return }
                AXObserverAddNotification(observer,finder,name as CFString,context)
            }
            await MainActor.run {
                guard !Task.isCancelled, self.enabled, self.pid == target else { return }
                self.ax = observer
                CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
                self.schedule()
            }
        }
    }

    // Finder may activate before the Dock animation has finished, when the
    // focused window is still nil. Retry once, only if the strip is missing.
    private func checkAfterTransition() {
        guard enabled, pid != nil else { return }
        afterTransition?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.afterTransition = nil
            if self.pid != nil && (!self.panel.isVisible || self.surface == nil) { self.schedule() }
        }
        afterTransition = item
        DispatchQueue.main.asyncAfter(deadline:.now()+0.65,execute:item)
    }

    // Mouse and AX notifications can arrive in bursts or go quiet during
    // window tracking. Use them to start one clock, not to enqueue frames.
    private func trackMotion() -> Bool {
        if tracking { return true }
        guard enabled, let surface, pid == surface.pid, !bar.editing, !navigating, panel.isVisible,
              let screen = panel.screen ?? NSScreen.main else { return false }
        motionScreens = NSScreen.screens.map(\.visibleFrame)
        pending?.cancel()
        pending = nil
        reading?.cancel()
        reading = nil
        changedDuringRequest = false
        beginFrames(on:screen)
        moveFrame()
        return true
    }

    private func beginFrames(on screen: NSScreen) {
        clock = FinderFrameClock(on:screen) { [weak self] in self?.moveFrame() }
    }

    private func moveFrame() {
        guard tracking, let surface else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else { finishMotion(); return }
        let point = NSEvent.mouseLocation
        // Confirm translation first. After that use the current pointer,
        // resampling only when the prediction exceeds its safety bound.
        if drag?.position(at:point) == nil {
            guard let top = NSScreen.screens.first?.frame.maxY, let rect = surface.read(top:top)
            else { hide(); schedule(); return }
            drag?.observe(rect)
            windowFrame = rect
        }
        placeWhileMoving(at:point)
    }

    private func placeWhileMoving(at point: CGPoint) {
        guard let windowFrame, let frame = FinderGeometry.moving(window:windowFrame,drag:drag,
                pointer:point,visible:motionScreens) else {
            // A stale screen or an inside gap is unsafe until remeasured.
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        bar.inToolbar = false
        panel.place(frame)
        if !panel.isVisible { panel.orderFrontRegardless() }
        if let current = panel.screen, current != clock?.screen { beginFrames(on:current) }
    }

    private func finishMotion() {
        let moved = tracking
        if moved && drag?.followsPointer == true { placeWhileMoving(at:NSEvent.mouseLocation) }
        endMotion()
        schedule(immediate:moved)
    }

    private func endMotion() {
        clock = nil
        drag = nil
        contentPress = false
        motionScreens.removeAll()
    }

    private func schedule(immediate: Bool = false) {
        guard enabled else { return }
        if tracking {
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            endMotion()
        }
        if immediate {
            pending?.cancel()
            pending = nil
            refresh()
            return
        }
        guard pending == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.refresh()
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.035,execute:item)
    }

    private struct Snapshot {
        let window: AXUIElement
        let bounds: CGRect
        let frame: CGRect?
        let inToolbar: Bool
        let folder: URL?

        // The focused window and toolbar can be slow to answer during a Dock
        // animation. Take only value snapshots of the screens on the UI thread.
        static func read(_ app: AXUIElement, screens: [(bounds:CGRect, visible:CGRect)],
                         locate: Bool) -> Snapshot? {
            guard !Task.isCancelled, let current = app.element(kAXFocusedWindowAttribute),
                  let top = screens.first?.bounds.maxY else { return nil }
            AXUIElementSetMessagingTimeout(current,0.18)
            guard let snapshot = current.geometry(top:top,window:true) else { return nil }
            let win = snapshot.frame
            guard let display = screens.max(by:{ win.areaIn($0.bounds) < win.areaIn($1.bounds) }),
                  !win.intersection(display.bounds).isEmpty, !Task.isCancelled else { return nil }
            var toolbar: CGRect?
            var occupied = [CGRect]()
            let outside = FinderGeometry.above(window:win,visible:screens.map { $0.visible })
            let inToolbar = outside == nil && win.maxY + FinderGeometry.height > display.visible.maxY
            if inToolbar,
               let tools = current.element("AXToolbar") ?? current.nodes(kAXChildrenAttribute)
                .first(where:{ $0.string(kAXRoleAttribute) == kAXToolbarRole }) {
                let items = tools.nodes(kAXChildrenAttribute)
                for item in items {
                    guard !Task.isCancelled else { return nil }
                    if let box = item.geometry(top:top) { occupied.append(box.frame) }
                }
                if occupied.count == items.count { toolbar = tools.geometry(top:top)?.frame }
            }
            let frame = outside ?? FinderGeometry.frame(window:win,visible:display.visible,toolbar:toolbar,controls:occupied)
            var folder: URL?
            if let doc = snapshot.document, let url = URL(string:doc), url.isFileURL,
               (url.host ?? "").isEmpty, url.path.hasPrefix("/") {
                folder = url.standardizedFileURL
            } else if locate, frame != nil, !Task.isCancelled {
                folder = FinderNavigation.current()?.folder
            }
            return Snapshot(window:current,bounds:win,frame:frame,inToolbar:inToolbar,folder:folder)
        }
    }

    private func refresh() {
        guard enabled, let app, let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              AXIsProcessTrusted() else { detach(); return }
        if reading != nil { changedDuringRequest = true; return }
        let screens = NSScreen.screens.map { (bounds:$0.frame,visible:$0.visibleFrame) }
        let request = revision
        let moving = panel.isVisible && NSEvent.pressedMouseButtons & 1 != 0
        let jumping = navigating
        let locate = automation && !moving && !jumping
        let first = window == nil
        let previous = window, cached = surface
        reading = Task.detached(priority:.userInitiated) { [weak self] in
            let result = Snapshot.read(app,screens:screens,locate:locate)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.reading = nil
                guard self.enabled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                else { self.detach(); return }
                if self.changedDuringRequest || jumping != self.navigating {
                    self.changedDuringRequest = false
                    self.schedule(immediate:moving)
                    if !moving { return }
                }
                guard self.revision == request else { return }
                guard let result, let top = screens.first?.bounds.maxY else { self.hide(); return }
                let target: FinderSurface?
                if let previous, let cached, CFEqual(previous,result.window) { target = cached }
                else { target = FinderSurface.match(pid:pid,window:result.bounds,top:top) }
                guard !first || target != nil || AppWindows.count(for:pid) != 0 else { self.hide(); return }
                self.update(result,target:target,moving:moving)
            }
        }
    }

    private func update(_ result: Snapshot, target: FinderSurface?, moving: Bool) {
        guard let frame = result.frame else {
            hide()
            noRoom = true
            notice("原窗口上方没有安全空位。将窗口稍向下移可显示地址栏。")
            return
        }
        if noRoom { noRoom = false; notice("") }
        if let window, !CFEqual(window,result.window) { hide() }
        window = result.window
        windowFrame = result.bounds
        surface = target
        bar.inToolbar = result.inToolbar
        if moving {
            drag?.observe(result.bounds)
            if panel.isVisible { panel.place(frame) }
            return
        }
        if let folder = result.folder {
            if bar.folder?.path != folder.path { revision &+= 1 }
            show(folder:folder,frame:frame)
        } else if !navigating { hide() }
    }

    private func show(folder: URL, frame: CGRect) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              folder.pathExtension.lowercased() != "savedsearch" else { hide(); return }
        if surface != nil {
            afterTransition?.cancel()
            afterTransition = nil
        }
        panel.place(frame)
        bar.display(folder)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    // The panel can outlive a tab switch. Verify the focused window and
    // its current folder again before committing a file from the strip.
    func confirm(_ folder: URL, action: @escaping () -> Void) {
        guard enabled, !navigating, let app, let window, panel.isVisible,
              bar.folder == folder, newFiles != nil else { return }
        let request = revision
        let canAskFinder = automation
        queue.async { [weak self] in
            guard let focused = app.element(kAXFocusedWindowAttribute), CFEqual(focused,window) else { return }
            let doc = focused.string(kAXDocumentAttribute).flatMap { URL(string:$0) }
            let actual = doc ?? (canAskFinder ? FinderNavigation.current()?.folder : nil)
            DispatchQueue.main.async {
                guard let self, self.enabled, self.revision == request, self.panel.isVisible,
                      self.bar.folder == folder, actual?.isFileURL == true, (actual?.host ?? "").isEmpty,
                      actual?.standardizedFileURL.path == folder.standardizedFileURL.path,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == self.pid
                else { return }
                action()
            }
        }
    }

    private func jump(_ destination: URL) {
        guard enabled, let folder = bar.folder, folder.path != destination.path, !navigating,
              panel.isVisible, let app, let window else { return }
        guard automation else {
            notice("请在「访达增强」的自动化权限中允许原窗口跳转。")
            bar.flash("lock.fill",good:false)
            return
        }
        navigating = true
        notice("")
        let request = revision
        queue.async { [weak self] in
            let ok = FinderNavigation.jump(from:folder,to:destination) {
                guard let focused = app.element(kAXFocusedWindowAttribute), CFEqual(focused,window) else { return false }
                return DispatchQueue.main.sync {
                    guard let self, self.enabled, self.automation, self.revision == request else { return false }
                    return self.bar.folder?.path == folder.path
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.navigating = false
                guard self.enabled else { return }
                if !ok && self.revision == request { self.bar.flash("exclamationmark.circle",good:false); self.notice("当前标签已变化，或访达未允许跳转。") }
                self.schedule()
            }
        }
    }
}

private extension CGRect {
    func areaIn(_ other: CGRect) -> CGFloat {
        let area = intersection(other)
        return area.isNull ? 0 : area.width * area.height
    }
}
