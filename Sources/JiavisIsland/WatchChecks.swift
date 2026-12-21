#if DEBUG
import AppKit
import CloudKit
import IslandCore

/// The test spins the main run loop while URLSession is in flight. Only the main queue accesses this cell.
private final class WatchResult<Value> { var value: Result<Value,Error>? }

extension SelfCheck {
    /// Isolated fake tasks, real TLS, the bundled helper and the same local socket as a Hook.
    /// The simulator option binds exclusively to loopback and never shares a user's configuration.
    static func watch(simulator: Bool = false) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("watch-" + UUID().uuidString.prefix(8))
        let suite = "app.jiavis.watch-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        try LocalData.ensure(root)
        let model = IslandModel(library:Library(root:root),defaults:defaults)
        let hub = model.watch
        defer {
            hub.disconnect()
            defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
        }
        precondition(hub.link == .off && !hub.replies && !hub.includeProject)
        let item = WristEvent(kind:.approval,agent:"Codex",project:"Island",summary:"pwd",deadline:Date()+85)
        let row = try WristCloudStore.record(item,source:"fixture")
        precondition(WristCloudStore.event(row) == item && !WristCloudStore.awaitingReceipt(row,for:item))
        precondition(row["payload"] == nil && row["project"] == nil && row["choice"] == nil)
        row.encryptedValues["choice"] = try JSONEncoder().encode(WristChoice(UUID(),.once))
        precondition(WristCloudStore.choice(row,for:item) == nil)
        row.encryptedValues["choice"] = try JSONEncoder().encode(WristChoice(item.id,.deny))
        precondition(WristCloudStore.choice(row,for:item)?.action == .deny)
        precondition(WristCloudStore.awaitingReceipt(row,for:item))
        row.encryptedValues["outcome"] = "denied"
        precondition(WristCloudStore.choice(row,for:item) == nil)
        precondition(WristCloudStore.event(row)?.result == .denied)
        precondition(!WristCloudStore.awaitingReceipt(row,for:WristCloudStore.event(row)!))
        for kind in WristEvent.Kind.allCases {
            let info = WristCloudStore.subscription(kind).notificationInfo!
            precondition((kind == .approval) == (info.category == WristCloudStore.category))
            precondition(info.desiredKeys == nil && info.alertBody != nil)
        }
        print("✓ Watch · CloudKit 私有字段、回执、过期拒绝与锁屏通知配置（离线）")

        guard WatchListener.supported else {
            if simulator { throw WatchListener.Failure.unavailable }
            print("需要 macOS 15 与 Xcode 16 或更高版本才能测试同网连接。")
            return
        }
        let helper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("jiavis")
        let server = PromptServer(root:root,helper:helper,received:{ model.accept($0) },finished:{ model.finish($0) })
        guard server.start() else { throw CocoaError(.fileWriteUnknown) }
        defer { server.stop() }
        model.interactive = true
        model.banners = false
        model.reply = { response,done in server.respond(response,completion:done) }
        hub.includeProject = true
        hub.replies = true
        hub.startNearby("127.0.0.1")
        guard wait(for:{ hub.link == .waiting || hub.link == .off },seconds:10), hub.link == .waiting else {
            print("Watch fixture: " + hub.status); fflush(stdout)
            throw WatchListener.Failure.unavailable
        }
        func network<Value>(_ body: @escaping () async throws -> Value) throws -> Value {
            let result = WatchResult<Value>()
            Task { @MainActor in
                do { result.value = .success(try await body()) } catch { result.value = .failure(error) }
            }
            guard wait(for:{ result.value != nil },seconds:20), let result = result.value else { throw URLError(.timedOut) }
            return try result.get()
        }
        let client: NearbyWatch?
        if simulator {
            client = nil
            print("WATCH_FIXTURE_READY"); fflush(stdout)
            guard wait(for:{ if case .compare = hub.link { return true }; return false },seconds:119)
            else { throw URLError(.timedOut) }
        } else {
            let peer = try network { try await NearbyWatch.pair("127.0.0.1") }
            precondition(hub.link == .compare(peer.comparison))
            let first = try network { try await peer.fetch() }
            precondition(first.state == .comparing && first.events.isEmpty)
            client = peer
        }
        hub.confirm()
        precondition(hub.link == .nearby)
        if let client {
            let first = try network { try await client.fetch() }
            precondition(first.state == .connected && first.events.isEmpty && first.revision != nil)
            let next = WatchResult<NearbyWatch.Response>()
            Task { @MainActor in
                do { next.value = .success(try await client.fetch(since:first.revision)) }
                catch { next.value = .failure(error) }
            }
            precondition(wait { hub.isWaiting } && next.value == nil)
            let start = ProcessInfo.processInfo.systemUptime
            hub.test()
            guard wait(for:{ next.value != nil }), let message = try next.value?.get() else { throw URLError(.timedOut) }
            precondition(message.revision != first.revision && message.events.first?.kind == .test)
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            print(String(format:"✓ Watch · held request to receipt on loopback %.1f ms (includes test run-loop tick)",elapsed))
            var bytes = try JSONSerialization.jsonObject(with:JSONEncoder().encode(client)) as! [String:Any]
            bytes["token"] = Data(repeating:0,count:32).base64EncodedString()
            let other = try JSONDecoder().decode(NearbyWatch.self,from:JSONSerialization.data(withJSONObject:bytes))
            let refused = try network { try await other.fetch() }
            precondition(refused.state == .disconnected && refused.events.isEmpty)
            bytes["certificate"] = Data(repeating:0,count:32).base64EncodedString()
            let mismatch = try JSONDecoder().decode(NearbyWatch.self,from:JSONSerialization.data(withJSONObject:bytes))
            do {
                _ = try network { try await mismatch.fetch() }
                preconditionFailure("a rotated TLS identity must not be accepted")
            } catch { /* expected */ }
        }
        let folder = root.appendingPathComponent("Island")
        try LocalData.ensure(folder)
        let notice = AgentSession(id:"demo",provider:"WorkBuddy",project:"Jarvis",detail:"never shared",
                                  state:.completed,updatedAt:Date()-20)
        hub.notice(notice)
        // The final non-UI case lets the desktop act first, then delivers a delayed Watch reply.
        let steps: [(allow:Bool,desktopFirst:Bool)] = simulator ? [(true,false),(false,false)] :
            [(true,false),(false,false),(false,true)]
        for (allow,desktopFirst) in steps {
            let input = Pipe(), output = Pipe()
            let hook = Process()
            hook.executableURL = helper
            hook.arguments = ["hook",allow ? "codex" : "claude","PermissionRequest"]
            hook.currentDirectoryURL = root
            hook.environment = ["JIAVIS_TEST_ROOT": root.path]
            hook.standardInput = input
            hook.standardOutput = output
            try hook.run()
            let message: [String:Any] = ["session_id":UUID().uuidString,"hook_event_name":"PermissionRequest",
                "cwd":folder.path,"tool_name":"Bash","tool_input":["command":allow ? "git status" : "ls -la"]]
            try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:message))
            try input.fileHandleForWriting.close()
            guard wait(for:{ !model.pending.isEmpty }), let request = model.pending.first else { throw URLError(.cannotParseResponse) }
            let choice = WristChoice(request.id,allow ? .once : .deny)
            if let client {
                let snapshot = try network { try await client.fetch() }
                precondition(snapshot.events.first?.id == request.id && snapshot.events.first?.kind == .approval)
                if desktopFirst {
                    model.respond(request,AgentDecision(request.id,.deny))
                    precondition(wait { model.pending.isEmpty && !hook.isRunning })
                    let late = try network { try await client.fetch(choice:.init(request.id,.once)) }
                    precondition(late.events.first(where:{ $0.id == request.id })?.result == .closed)
                } else {
                    let result = try network { try await client.fetch(choice:choice) }
                    precondition(result.events.first(where:{ $0.id == request.id })?.result == (allow ? .allowed : .denied))
                    let replay = WristChoice(request.id,allow ? .deny : .once)
                    let after = try network { try await client.fetch(choice:replay) }
                    precondition(after.events == result.events)
                }
            }
            guard wait(for:{ !hook.isRunning && model.pending.isEmpty },seconds:simulator ? 87 : 4),
                  let json = try JSONSerialization.jsonObject(with:output.fileHandleForReading.readDataToEndOfFile()) as? [String:Any],
                  let reply = json["hookSpecificOutput"] as? [String:Any], let decision = reply["decision"] as? [String:Any],
                  decision["behavior"] as? String == (allow ? "allow" : "deny") else { throw URLError(.badServerResponse) }
            if desktopFirst { print("✓ Mac handled first · late Watch allow ignored") }
            else { print(allow ? "✓ Watch → Codex · allow" : "✓ Watch → Claude Code · deny") }
            fflush(stdout)
        }
        if simulator { _ = wait(for:{ false },seconds:5) }
        if let client {
            let disconnected = try network { try await client.fetch(disconnect:true) }
            precondition(disconnected.state == .disconnected && wait { hub.link == .off })
            precondition(hub.events.isEmpty && !hub.includeProject && !hub.replies)
            hub.includeProject = true
            hub.replies = true
            model.interactive = false
            model.interactive = true
            precondition(!hub.replies && hub.includeProject)
            hub.startNearby("127.0.0.1")
            precondition(wait { hub.link == .waiting })
        }
        model.hideProjects = true
        precondition(hub.link == .off && hub.events.isEmpty && !hub.includeProject && !hub.replies)
        print("✓ Apple Watch · TLS、配对隔离、单次审批、拒绝与隐私断开")
    }
}
#endif
