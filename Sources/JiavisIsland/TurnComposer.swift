import AppKit
import SwiftUI
import IslandCore

/// Keystrokes invalidate the composer only, never the transcript. Drafts are
/// scoped to a session and cannot survive privacy mode or app termination.
final class TurnRelay: ObservableObject {
    enum Route {
        case appServer, desktop, handoff
        static func available(_ item: AgentSession) -> Self {
            if CodexTurn.eligible(item), CodexSocket.address() != nil { return .appServer }
            if item.isLive, let bundle = DesktopTurn.bundle(item), AXIsProcessTrusted(),
               !NSRunningApplication.runningApplications(withBundleIdentifier:bundle).isEmpty { return .desktop }
            return .handoff
        }
    }

    @Published private(set) var drafts = [String:String]()
    @Published private(set) var sending = [String:UUID]()
    @Published private(set) var results = [String:TurnResult]()

    func resetResult(_ id: String) { results[id] = nil }

    func clear() {
        drafts.removeAll()
        sending.removeAll()
        results.removeAll()
    }

    static func sameTurn(_ item: AgentSession, _ active: AgentSession) -> Bool {
        guard item.isLive, active.isLive, item.id == active.id, item.provider == active.provider,
              item.cwd == active.cwd, item.turnID == active.turnID else { return false }
        return item.turnID != nil || item.startedAt == active.startedAt
    }

    func prune(previous: [AgentSession], current: [AgentSession]) {
        for id in drafts.keys where !current.contains(where:{ $0.id == id }) { drafts[id] = nil }
        for id in results.keys {
            guard let before = previous.first(where:{ $0.id == id }),
                  current.contains(where:{ Self.sameTurn(before,$0) }) else {
                results[id] = nil
                continue
            }
        }
    }

    func edit(_ id: String, _ text: String) {
        drafts[id] = text.isEmpty ? nil : text
        if results[id] == .sent || results[id] == .submitted || results[id] == .manualSend || results[id] == .draft { results[id] = nil }
    }

    func dispatch(_ command: TurnCommand, item: AgentSession, route: Route, model: IslandModel) {
        let id = item.id
        guard command.valid, !model.hideProjects, sending[id] == nil,
              let active = model.activity.first(where:{ $0.id == id }), model.selected?.id == id,
              Self.sameTurn(item,active) else { return }
        if model.runs.owns(id) {
            sending[id] = UUID()
            model.runs.send(command,item:active) { [weak self] result in
                self?.sending[id] = nil
                self?.results[id] = result
                if result == .sent { self?.drafts[id] = nil }
            }
            return
        }
        guard DesktopTurn.bundle(active) != nil else { return }
        if route == .handoff { transfer(command,item:item,model:model); return }
        let token = UUID()
        sending[id] = token
        results[id] = nil
        let unique = model.activity.filter { $0.provider == item.provider && $0.title == item.title }.count == 1
        DispatchQueue.global(qos:.userInitiated).async { [weak self,weak model] in
            let result: TurnResult
            if route == .appServer, let channel = try? CodexSocket() {
                result = CodexTurn.deliver(command,to:item,call:channel.call)
            } else if route == .desktop {
                result = DesktopTurn.deliver(command,to:item,unique:unique)
            } else { result = .noConnection }
            DispatchQueue.main.async { [weak self,weak model] in
                guard let self, self.sending[id] == token else { return }
                self.sending[id] = nil
                guard let model, !model.hideProjects else { return }
                let submitted = result == .sent || result == .submitted
                if submitted, case .steer(let text) = command, self.drafts[id] == text { self.drafts[id] = nil }
                if model.activity.contains(where:{ Self.sameTurn(item,$0) }) { self.results[id] = result }
                if submitted || result == .stopping { model.refresh() }
            }
        }
    }

    func transfer(_ command: TurnCommand, item: AgentSession, model: IslandModel) {
        guard !model.hideProjects, model.focused?.id == item.id else { return }
        if case .steer(let text) = command {
            guard command.valid else { return }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(text,forType:.string) else { model.report("复制失败"); return }
        }
        model.jump(item)
    }
}

struct TurnComposer: View {
    let item: AgentSession
    let model: IslandModel
    @ObservedObject var relay: TurnRelay
    @State private var route = TurnRelay.Route.handoff
    @State private var help = false

    private var text: String { relay.drafts[item.id] ?? "" }
    private var busy: Bool { relay.sending[item.id] != nil }
    private var result: TurnResult? { relay.results[item.id] }
    private var canSend: Bool { TurnCommand.steer(text).valid && !busy }
    private var handoff: Bool { !model.runs.owns(item.id) && (route == .handoff || result == .noConnection || result == .uncertain || result == .changed) }
    private var label: String {
        if busy { return "正在核对目标会话…" }
        if text.utf8.count > 8192 { return "指引过长，请缩短到 8 KB 内" }
        if let result { return result.message }
        if model.runs.owns(item.id) { return "由 iPhone 发起 · 实时输出" }
        switch route {
        case .appServer: return "Codex 本机服务 · 当前轮次"
        case .desktop: return "桌面控制 · 仅限客户端当前打开的会话"
        case .handoff: return "需到 \(item.provider) 确认发送或停止"
        }
    }

    var body: some View {
        VStack(spacing:7) {
            HStack(spacing:7) {
                TextField("给 \(item.provider) 补充指引…",text:Binding(get:{ text },set:{ relay.edit(item.id,$0) }),axis:.vertical)
                    .textFieldStyle(.plain).font(.system(size:13)).lineLimit(1...4)
                    .layoutPriority(1).disabled(busy)
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        relay.dispatch(.interrupt,item:item,route:route,model:model)
                    } label: {
                        Label(handoff ? "前往停止" : "停止",systemImage:handoff ? "arrow.up.right" : "stop.fill")
                            .font(.system(size:11,weight:.medium)).foregroundStyle(Color.coral)
                            .fixedSize().padding(.horizontal,8).frame(height:26)
                            .background(Color.coral.opacity(0.10),in:Capsule())
                    }.buttonStyle(.plain).disabled(result == .stopping)
                    Button {
                        relay.dispatch(.steer(text),item:item,route:route,model:model)
                    } label: {
                        if handoff {
                            Text("复制并前往").font(.system(size:11,weight:.semibold)).fixedSize()
                                .padding(.horizontal,9).frame(height:26)
                                .background(canSend ? Color.jade : Color.wash,in:Capsule())
                                .foregroundStyle(canSend ? Color.ink : Color.muted)
                        } else {
                            Image(systemName:"arrow.up.circle.fill").font(.system(size:25))
                                .foregroundStyle(Color.jade).frame(width:27,height:27)
                        }
                    }.buttonStyle(.plain).disabled(!canSend).opacity(canSend || handoff ? 1 : 0.38)
                        .keyboardShortcut(.return,modifiers:.command)
                        .accessibilityLabel(handoff ? "复制指引并前往客户端" : "发送指引")
                        .help((handoff ? "复制并前往" : "发送指引") + "  ⌘↩")
                }
            }.padding(.leading,13).padding(.trailing,9).padding(.vertical,8)
                .background(Color.surface,in:RoundedRectangle(cornerRadius:15))
                .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(Color.line))
            HStack(spacing:5) {
                Button { help.toggle() } label: {
                    Label(label,systemImage:"info.circle").lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(result == .sent || result == .submitted || result == .stopping ? Color.jade : Color.muted)
                }.buttonStyle(.plain).popover(isPresented:$help,arrowEdge:.bottom) { info }
                Spacer()
                if !handoff && canSend {
                    Button("复制并前往") { relay.transfer(.steer(text),item:item,model:model) }
                        .foregroundStyle(Color.ocean).buttonStyle(.plain)
                } else if handoff {
                    Button("如何接通") { help = true }.buttonStyle(.plain).foregroundStyle(Color.ocean)
                }
            }.font(.system(size:11)).padding(.horizontal,5)
        }.padding(.horizontal,22).padding(.bottom,15)
            .onAppear { route = .available(item) }
            .onChange(of:item.turnID) { _ in route = .available(item) }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                route = .available(item)
            }
    }

    private var info: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("向正在运行的会话发指引").font(.headline)
            if item.provider == "Codex" {
                Text("本机 App Server 已加载当前线程时，可直接向对应轮次发送和停止。工作台不会另起一个任务。")
            }
            Text("桌面控制需要在系统设置里允许 jiavis-island 使用辅助功能，并让客户端显示目标会话。只有识别到当前会话和对应按钮才会操作。")
            Text("也可复制并前往客户端，手动粘贴并发送。草稿仅留在工作台内存中。").foregroundStyle(.secondary)
            HStack {
                Button("打开辅助功能设置") {
                    help = false
                    if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                Button("重新检测") { relay.resetResult(item.id); route = .available(item); help = false }
            }
        }.font(.system(size:12)).lineSpacing(3).fixedSize(horizontal:false,vertical:true).padding(16).frame(width:314)
    }
}
