import AppKit
import CoreServices
import IslandCore

/// FSEvents coalesces bursts of writes. Discovery runs on a background serial queue.
final class ActivityMonitor {
    private let queue = DispatchQueue(label: "app.jiavis.island.activity", qos: .utility)
    private var reader: ActivityReader
    private let home: URL
    private let bridge: Bridge
    private var stream: FSEventStreamRef?
    private var timer: DispatchSourceTimer?
    private var notices = Notices()
    private var events: [AgentSession] = []
    private var selection: (id:String,limit:Int,includeTools:Bool,page:TranscriptPage,receive:([SessionStep],Bool) -> Void)?
    private var revision: String?
    private var phone: (id:String,page:TranscriptPage,receive:([SessionStep]) -> Void)?
    private var phoneRevision: String?
    private var lastRefresh = Date.distantPast
    private let update: ([AgentSession], [AgentSession]) -> Void

    init(home: URL, root: URL, update: @escaping ([AgentSession], [AgentSession]) -> Void) {
        self.home = home
        reader = ActivityReader(home: home, includeTitles: true, sources: .load(root:root))
        bridge = Bridge(root: root)
        self.update = update
    }

    func start() { queue.async { [self] in listen() } }

    func configure(_ sources: AgentSources) {
        queue.async { [self] in
            invalidate()
            reader = ActivityReader(home:home, includeTitles:true, sources:sources)
            notices = Notices()
            listen()
        }
    }

    private func listen() {
        try? LocalData.ensure(bridge.events)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                          retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                              | kFSEventStreamCreateFlagNoDefer)
        let paths = (reader.watchPaths + [bridge.events]).map(\.path)
        stream = FSEventStreamCreate(nil, { _, context, count, paths, flags, _ in
            guard let context else { return }
            let owner = Unmanaged<ActivityMonitor>.fromOpaque(context).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
            let urls = (array as? [String] ?? []).map { URL(fileURLWithPath: $0) }
            let full = (0..<count).contains { flags[$0] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
            owner.refresh(changed: urls, rescan: full)
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.30, flags)
        var started = false
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            started = FSEventStreamStart(stream)
        }
        refresh(rescan: true)
        let tick = DispatchSource.makeTimerSource(queue: queue)
        tick.schedule(deadline: .now() + 5, repeating: started ? 20 : 5, leeway: .seconds(2))
        tick.setEventHandler { [weak self, started] in self?.refresh(rescan: !started) }
        timer = tick
        tick.resume()
    }

    func inspect(_ id: String?, limit: Int, includeTools: Bool = false, receive: @escaping ([SessionStep],Bool) -> Void) {
        queue.async { [self] in
            selection = id.map { ($0,limit,includeTools,TranscriptPage(),receive) }
            revision = nil
            publishSteps(force:true)
        }
    }

    private func publishSteps(force: Bool = false) {
        guard let selection else { return }
        let next = reader.revision(for:selection.id)
        guard force || next != revision else { return }
        revision = next
        let steps = reader.steps(for:selection.id,limit:selection.limit,includeTools:selection.includeTools,page:selection.page)
        let hasEarlier = selection.page.hasEarlier
        DispatchQueue.main.async { selection.receive(steps,hasEarlier) }
    }

    // A phone read must not change the selected Mac transcript.
    func mobileSteps(_ id: String, receive: @escaping ([SessionStep]) -> Void) {
        queue.async { [self] in
            let steps = reader.steps(for:id,limit:12,includeTools:false,page:TranscriptPage())
            DispatchQueue.main.async { receive(steps) }
        }
    }

    // Independent incremental cursor, so opening a phone detail never steals
    // the visible Mac conversation and an idle session incurs no log reads.
    func follow(_ id: String?, receive: @escaping ([SessionStep]) -> Void) {
        queue.async { [self] in
            phone = id.map { ($0,TranscriptPage(),receive) }
            phoneRevision = nil
            publishPhone(force:true)
        }
    }

    private func publishPhone(force: Bool = false) {
        guard let phone else { return }
        let revision = reader.revision(for:phone.id)
        guard force || revision != phoneRevision else { return }
        phoneRevision = revision
        let rows = reader.steps(for:phone.id,limit:72,includeTools:false,page:phone.page)
        DispatchQueue.main.async { phone.receive(rows) }
    }

    func rescan() { queue.async { [self] in refresh(rescan: true) } }

    private func refresh(changed: [URL] = [], rescan: Bool = false) {
        let now = Date()
        let full = rescan || now.timeIntervalSince(lastRefresh) >= 60
        if full || changed.contains(where: { $0.pathExtension == "json" }) {
            events = bridge.sessions(now: now, cleanup: full)
        }
        if full { lastRefresh = now }
        let live = reader.poll(now: now, changed: changed, rescan: full)
        let merged = AgentSession.merge(live + events, now: now)
        let alerts = notices.update(merged, now: now)
        publishSteps()
        publishPhone()
        DispatchQueue.main.async { [update] in update(merged, alerts) }
    }

    func stop() { queue.sync { invalidate() } }

    private func invalidate() {
        timer?.cancel()
        timer = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }
}
