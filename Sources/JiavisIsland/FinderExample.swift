#if DEBUG
import AppKit
import Combine
import IslandCore
import SwiftUI

/// A first-run, permission-free exercise. Reuse the native strip, menu and
/// writer. The example never queries Finder or browses outside its own folder.
private final class SampleArea: NSView {
    var newMenu: (() -> NSMenu?)?
    override func hitTest(_ point: NSPoint) -> NSView? {
        if NSApp.currentEvent?.type == .rightMouseDown { return self }
        return super.hitTest(point)
    }
    override func menu(for event: NSEvent) -> NSMenu? { newMenu?() }
}

@MainActor
final class FinderExample: NSObject, NSWindowDelegate {
    private let host = NSWindow(contentRect:NSRect(x:0,y:0,width:622,height:352),
        styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:true)
    private let area = SampleArea()
    private let root: URL
    private let bar: FinderBar
    private lazy var panel = AddressPanel(bar)
    private var options = FinderOptions()
    private var current: URL
    private var menu: FinderMenu?
    private var observe: AnyCancellable?
    private lazy var native = FileCreationMenu(snapshot:{ [weak self] in self?.menu },target:{ [weak self] in self?.current }) {
        [weak self] menu, folder, id in self?.create(menu,folder,id)
    }

    init(feature: FinderFeature, location: URL) throws {
        root = location.appendingPathComponent("示例空间",isDirectory:true)
        current = root.appendingPathComponent("产品设计/移动端/交付",isDirectory:true)
        bar = FinderBar(root:root)
        super.init()
        try LocalData.ensure(current)
        host.title = "访达增强 · 独立试用窗口"
        host.minSize = NSSize(width:380,height:256)
        host.isReleasedWhenClosed = false
        host.delegate = self
        host.contentView = area
        area.newMenu = { [weak self] in self?.native.make(.contextualMenuForContainer) }
        bar.navigate = { [weak self] in self?.enter($0) }
        bar.openSettings = feature.openSettings
        observe = feature.$options.removeDuplicates().sink { [weak self] value in
            guard let self else { return }
            self.options = value
            self.menu = FinderMenu(value,roots:[self.root])
            self.refresh()
            self.position()
        }
    }

    func show() {
        if !host.isVisible { host.center() }
        host.makeKeyAndOrderFront(nil)
        position()
    }
    private func enter(_ folder: URL) {
        guard FinderCreate.allows(folder,under:[root]), folder.resolvingSymlinksInPath().path == folder.path else {
            bar.flash("lock.fill",good:false)
            refresh("仅可前往「示例空间」中的文件夹。")
            return
        }
        current = folder
        refresh()
    }

    private func create(_ source: FinderMenu, _ folder: URL, _ id: String) {
        guard source == menu, folder.path == current.path,
              let templates = Bundle.main.resourceURL?.appendingPathComponent("FinderTemplates") else { return }
        do {
            let file = try FinderCreate.create(id,in:folder,roots:[root],options:options,resources:templates)
            refresh("已新建 " + file.lastPathComponent)
        } catch { refresh(error.localizedDescription) }
    }

    private func refresh(_ note: String = "") {
        bar.display(current)
        let urls = (try? FileManager.default.contentsOfDirectory(at:current,includingPropertiesForKeys:nil,
                       options:.skipsHiddenFiles))?.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []
        let content = SampleContents(name:current.lastPathComponent,urls:urls,options:options,note:note) {
            [weak self] in self?.enter($0)
        }
        if let view = area.subviews.first as? NSHostingView<SampleContents> { view.rootView = content }
        else {
            let view = NSHostingView(rootView:content)
            view.frame = area.bounds
            view.autoresizingMask = [.width,.height]
            area.addSubview(view)
        }
    }

    /// Exercise the real buttons and file writer in a fresh test fixture.
    /// Keep both windows off screen and leave Finder and the system clipboard alone.
    func exercise(feature: FinderFeature, capture: URL) throws {
        let start = current
        let parent = start.deletingLastPathComponent()
        let initial = feature.options
        guard initial == FinderOptions(), let first = area.newMenu?()?.items.first?.submenu,
              first.numberOfItems == 9 else { throw CocoaError(.fileReadUnknown) }
        bar.navigate?(parent)
        precondition(current.path == parent.path)
        first.performActionForItem(at:0)
        precondition(tryContents(start).isEmpty && tryContents(parent).count == 1)
        bar.navigate?(start)
        feature.change { $0.enabled = false }
        precondition(area.newMenu?() == nil)
        first.performActionForItem(at:1)
        feature.change { $0.enabled = true }
        first.performActionForItem(at:1)
        precondition(tryContents(start).isEmpty)
        guard let fresh = area.newMenu?()?.items.first?.submenu else { throw CocoaError(.fileReadUnknown) }
        for index in [1,2,3,4,5,5] { fresh.performActionForItem(at:index) }
        let files = tryContents(start)
        precondition(files.count == 6 && files.contains("新建 JSON 2.json"))
        feature.change { $0.newFile = false }
        precondition(area.newMenu?() == nil && options.showsAddress)
        feature.change { $0.newFile = true }
        precondition(feature.options == initial)
        guard let view = area.subviews.first as? NSHostingView<SampleContents> else { throw CocoaError(.fileReadUnknown) }
        let preview = VStack(spacing:0) {
            BarSample(path:start.path,root:root).frame(width:582,height:FinderGeometry.height)
            view.rootView.frame(width:622,height:352).clipShape(RoundedRectangle(cornerRadius:12))
        }.padding(20).background(Color(nsColor:.underPageBackgroundColor))
        try Preview.save(preview,to:capture.appendingPathComponent("finder-example.png"),scheme:.light)
        try Preview.save(preview,to:capture.appendingPathComponent("finder-example-dark.png"),scheme:.dark)
    }

    private func tryContents(_ folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath:folder.path)) ?? ["<unreadable>"]
    }

    /// Run on the host's actual displays, with a non-interactive pair of
    /// windows. Call the layout step directly so this test never takes focus.
    func exerciseDisplays(to file: URL) async throws {
        enum DisplayFailure: Error { case misplaced, coversToolbar }
        let prior = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for surface in [host,panel] {
            surface.alphaValue = 0
            surface.ignoresMouseEvents = true
            surface.hasShadow = false
        }
        host.orderBack(nil)
        defer { hide(); host.orderOut(nil) }
        var moves = 0, hidden = 0, maxError: CGFloat = 0
        var samples = [Double](), intervals = [Double](), stale = 0
        guard let top = NSScreen.screens.first?.frame.maxY else { throw DisplayFailure.misplaced }
        let visible = NSScreen.screens.map(\.visibleFrame)
        for screen in NSScreen.screens {
            let bounds = screen.visibleFrame
            guard bounds.width >= 480, bounds.height >= 410 else { continue }
            for width in [460,600,730,390,850,960] {
                let w = min(CGFloat(width),bounds.width-30)
                let frame = CGRect(x:floor(bounds.midX-w/2),y:bounds.maxY-376,width:w,height:295)
                host.setFrame(frame,display:true)
                layoutBar()
                let error = max(abs(panel.frame.minY-host.frame.maxY),abs(panel.frame.midX-host.frame.midX))
                guard host.screen === screen, panel.screen === screen, panel.isVisible, error <= 1,
                      panel.frame.width <= host.frame.width, !panel.isKeyWindow else { throw DisplayFailure.misplaced }
                moves += 1
                maxError = max(maxError,error)
            }
            // WindowServer omits zero-alpha windows. Use a clear, borderless,
            // non-interactive surface with a real window number for this test.
            let probe = NSWindow(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
            probe.isOpaque = false
            probe.backgroundColor = .clear
            probe.ignoresMouseEvents = true
            probe.hasShadow = false
            probe.animationBehavior = .none
            defer { probe.orderOut(nil) }
            let w = min(620,bounds.width-80)
            probe.setFrame(CGRect(x:floor(bounds.midX-w/2),y:floor(bounds.midY-145),width:w,height:280),display:true)
            probe.orderBack(nil)
            try await Task.sleep(nanoseconds:32_000_000)
            let pid = ProcessInfo.processInfo.processIdentifier
            guard let target = FinderSurface.match(pid:pid,window:probe.frame,top:top),
                  target.id == CGWindowID(probe.windowNumber),
                  FinderSurface(pid:0,id:target.id).read(top:top) == nil else { throw DisplayFailure.misplaced }
            let origin = probe.frame
            let start = NSPoint(x:origin.midX,y:origin.maxY-21)
            guard var drag = FinderDrag(window:origin,pointer:start) else { throw DisplayFailure.misplaced }
            probe.setFrameOrigin(NSPoint(x:origin.minX+6,y:origin.minY))
            try await Task.sleep(nanoseconds:42_000_000)
            guard let first = target.read(top:top), first == probe.frame else { throw DisplayFailure.misplaced }
            drag.observe(first)
            // Drive the real AppKit clock. Simulating one perfectly timed
            // event per position misses stalls between window updates.
            let (ticks,signal) = AsyncStream<Double>.makeStream(bufferingPolicy:.bufferingNewest(1))
            var delivered = 0
            var frames: FinderFrameClock? = FinderFrameClock(on:screen) {
                delivered += 1
                signal.yield(ProcessInfo.processInfo.systemUptime)
            }
            var iterator = ticks.makeAsyncIterator()
            var last: Double?
            for i in 0..<48 {
                guard let tick = await iterator.next() else { throw DisplayFailure.misplaced }
                if let last { intervals.append((tick-last)*1000) }
                last = tick
                let dx = round(min((bounds.width-w)/2-10,164) * sin(Double(i)*0.23))
                let dy = round(min((bounds.height-360)/2,94) * sin(Double(i)*0.31))
                probe.setFrameOrigin(NSPoint(x:origin.minX+dx,y:origin.minY+dy))
                let pointer = NSPoint(x:start.x+dx,y:start.y+dy)
                let began = ProcessInfo.processInfo.systemUptime
                guard let frame = FinderGeometry.moving(window:probe.frame,drag:drag,pointer:pointer,visible:visible)
                else { throw DisplayFailure.misplaced }
                panel.place(frame)
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                guard let observed = target.read(top:top) else { throw DisplayFailure.misplaced }
                if observed.origin != probe.frame.origin { stale += 1 }
                drag.observe(observed)
                let gap = max(abs(probe.frame.maxY-panel.frame.minY),abs(probe.frame.midX-panel.frame.midX))
                guard gap <= 1, !panel.isKeyWindow else { throw DisplayFailure.misplaced }
                samples.append(elapsed*1000)
                maxError = max(maxError,gap)
            }
            guard frames?.screen == screen else { throw DisplayFailure.misplaced }
            let stopped = delivered
            frames = nil
            signal.finish()
            try await Task.sleep(nanoseconds:42_000_000)
            guard delivered == stopped, target.read(top:top) == probe.frame else { throw DisplayFailure.misplaced }
            host.setFrameTopLeftPoint(NSPoint(x:host.frame.minX,y:bounds.maxY))
            layoutBar()
            guard !panel.isVisible else { throw DisplayFailure.coversToolbar }
            hidden += 1
        }
        guard !samples.isEmpty else { throw DisplayFailure.misplaced }
        samples.sort()
        intervals.sort()
        let result: [String:Any] = ["screens":hidden,"positions":moves,"maxError":maxError,
            "dragSamples":samples.count,"delayedReads":stale,"positionP95ms":samples[samples.count*95/100],
            "frameP95ms":intervals[intervals.count*95/100],"maxFrameMs":intervals.last ?? 0,
            "unchangedFrontApp":prior == NSWorkspace.shared.frontmostApplication?.processIdentifier]
        try JSONSerialization.data(withJSONObject:result).write(to:file,options:.atomic)
    }

    private func position() {
        guard host.isMainWindow else { hide(); return }
        layoutBar()
    }

    private func layoutBar() {
        guard options.showsAddress, host.isVisible, !host.isMiniaturized,
              let screen = host.screen, let frame = FinderGeometry.frame(window:host.frame,visible:screen.visibleFrame,
                                                                         toolbar:nil,controls:[]) else { hide(); return }
        panel.place(frame)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    private func hide() { bar.cancel(); panel.orderOut(nil) }
    func windowDidMove(_ notification: Notification) { position() }
    func windowDidResize(_ notification: Notification) { position() }
    func windowDidChangeScreen(_ notification: Notification) { position() }
    func windowDidBecomeMain(_ notification: Notification) { position() }
    func windowDidResignMain(_ notification: Notification) { hide() }
    func windowDidMiniaturize(_ notification: Notification) { hide() }
    func windowWillClose(_ notification: Notification) { hide() }
}

private struct SampleContents: View {
    let name: String
    let urls: [URL]
    let options: FinderOptions
    let note: String
    let open: (URL) -> Void
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Image(nsImage:FinderBar.folderIcon).resizable().frame(width:20,height:20)
                Text(name).font(.headline)
                Spacer()
                Text("仅操作示例目录").foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            if urls.isEmpty {
                VStack(spacing:12) {
                    Image(systemName:"folder.badge.plus").font(.system(size:36)).foregroundStyle(Color.accentColor)
                    Text(options.offersFiles ? "右键点空白处，新建第一份文件" : "「右键新建文件」已暂停")
                        .font(.headline)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:124),spacing:12)],spacing:20) {
                        ForEach(urls,id:\.self) { url in
                            let dir = url.hasDirectoryPath
                            Button { if dir { open(url) } } label: {
                                VStack(spacing:6) {
                                    Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable().frame(width:46,height:46)
                                    Text(url.lastPathComponent).font(.callout).lineLimit(2).multilineTextAlignment(.center)
                                }
                            }.buttonStyle(.plain)
                        }
                    }.padding(18)
                }
            }
            Divider()
            Text(note.isEmpty ? "这是试用窗口，未控制系统访达。上方空间不足时，请向下移动窗口。" : note)
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(14)
        }.background(Color(nsColor:.controlBackgroundColor))
    }
}
#endif
