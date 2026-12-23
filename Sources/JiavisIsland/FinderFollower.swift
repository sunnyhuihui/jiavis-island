import AppKit
import ApplicationServices
import IslandCore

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

    func sample(top: CGFloat, receive: @escaping @MainActor (CGRect?) -> Void) -> Task<Void,Never> {
        Task.detached(priority:.high) {
            let rect = read(top:top)
            await MainActor.run { if !Task.isCancelled { receive(rect) } }
        }
    }

    static func attached(to rect: CGRect) -> CGRect? {
        guard let screen = NSScreen.screens.max(by:{ rect.areaIn($0.frame) < rect.areaIn($1.frame) }) else { return nil }
        return FinderGeometry.frame(window:rect,visible:screen.visibleFrame,toolbar:nil,controls:[])
    }

    func read(top: CGFloat) -> CGRect? {
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow,id) as? [[String:Any]],
              let row = rows.first, row[kCGWindowNumber as String] as? CGWindowID == id else { return nil }
        return Self.bounds(row,owner:pid,top:top)
    }
}

final class FinderFollower {
    private let bar = FinderBar()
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
    private var motion: Task<Void,Never>?
    private var drag: FinderDrag?
    private var tracking = false
    private var anotherMove = false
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
                                                          object:nil,queue:.main) { [weak self] _ in self?.schedule() }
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
                    self.drag = FinderDrag(window:frame,pointer:NSEvent.mouseLocation)
                }
            } else if event.type == .leftMouseDragged {
                if !self.trackMotion() { self.schedule(immediate:true) }
            } else {
                let moved = self.tracking
                self.endMotion()
                self.schedule(immediate:moved)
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

    // The normal AX query also reads the folder, toolbar and tab. While
    // dragging we only need one window's bounds. Keep one read in flight,
    // discard obsolete positions, and never put a timer on the idle path.
    private func trackMotion() -> Bool {
        guard enabled, let surface, pid == surface.pid, !bar.editing, !navigating,
              tracking || panel.isVisible else { return false }
        if let predicted = drag?.position(at:NSEvent.mouseLocation),
           let frame = FinderSurface.attached(to:predicted) {
            placeWhileMoving(frame)
        }
        if motion != nil { anotherMove = true; return true }
        guard let top = NSScreen.screens.first?.frame.maxY else { return false }
        if !tracking {
            tracking = true
            pending?.cancel()
            pending = nil
            reading?.cancel()
            reading = nil
            changedDuringRequest = false
        }
        motion = surface.sample(top:top) { [weak self] rect in
            guard let self, self.tracking else { return }
            self.motion = nil
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == surface.pid
            else { self.detach(); return }
            guard let rect else { self.hide(); self.schedule(immediate:true); return }
            self.drag?.observe(rect)
            if self.windowFrame != rect {
                self.windowFrame = rect
                let estimate = self.drag?.position(at:NSEvent.mouseLocation)
                if let frame = estimate.flatMap(FinderSurface.attached) ?? FinderSurface.attached(to:rect) {
                    self.placeWhileMoving(frame)
                } else if self.panel.isVisible {
                    // An inside gap needs a complete toolbar check after the drag.
                    self.panel.orderOut(nil)
                }
            }
            if self.anotherMove {
                self.anotherMove = false
                _ = self.trackMotion()
            }
        }
        return true
    }

    private func placeWhileMoving(_ frame: CGRect) {
        bar.inToolbar = false
        panel.place(frame)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func endMotion() {
        drag = nil
        tracking = false
        anotherMove = false
        motion?.cancel()
        motion = nil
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
            let inToolbar = win.maxY + FinderGeometry.height > display.visible.maxY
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
            let frame = FinderGeometry.frame(window:win,visible:display.visible,toolbar:toolbar,controls:occupied)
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
            let target = result.flatMap { snapshot -> FinderSurface? in
                if let previous, let cached, CFEqual(previous,snapshot.window) { return cached }
                guard let top = screens.first?.bounds.maxY else { return nil }
                return FinderSurface.match(pid:pid,window:snapshot.bounds,top:top)
            }
            let onScreen = !first || target != nil || (result != nil && AppWindows.count(for:pid) != 0)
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
                guard onScreen, let result else { self.hide(); return }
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
