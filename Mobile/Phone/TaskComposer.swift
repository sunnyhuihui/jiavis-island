import SwiftUI

struct TaskComposer: View {
    @ObservedObject var store: MobileStore
    let opened: (UUID) -> Void
    let source: String?
    @Environment(\.dismiss) private var dismiss
    @State private var agent: TaskAgent?
    @State private var project: UUID?
    @State private var text = ""
    @State private var pending: MobileAction?
    @State private var submitting = false
    @State private var problem = ""
    @FocusState private var focused: Bool

    init(store: MobileStore, source: String? = nil, prompt: String = "", opened: @escaping (UUID) -> Void) {
        self.store = store
        self.opened = opened
        self.source = source
        _text = State(initialValue:prompt)
        _agent = State(initialValue:store.frame?.agents?.first { $0.rawValue == source })
    }

    private var agents: [TaskAgent] { store.frame?.agents ?? [] }
    private var folders: [MobileWorkspace] { store.frame?.workspaces ?? [] }
    private var selected: TaskAgent? { agent ?? agents.first }
    private var workspace: MobileWorkspace? { folders.first { $0.id == (project ?? folders.first?.id) } }
    private var action: MobileAction? {
        guard let selected, agents.contains(selected), let workspace else { return nil }
        let value = MobileAction(.start,target:workspace.id,text:text,agent:selected)
        return value.valid() ? value : nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                ScrollViewReader { reader in
                    form
                        .scrollDismissesKeyboard(.interactively)
                        .onChange(of:focused) { _,active in
                            if active { reader.scrollTo("input",anchor:.center) }
                        }
                        .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardDidShowNotification)) { _ in
                            if focused { reader.scrollTo("input",anchor:.center) }
                        }
                }
                submitButton
            }.background(Color.paper)
            .navigationTitle("新任务").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("取消") { dismiss() }.disabled(submitting)
                }
            }
            .interactiveDismissDisabled(submitting)
            .alert("在 Mac 上发起任务？",isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),presenting:pending) { request in
                Button("取消",role:.cancel) {}
                Button("确认发送") { submit(request) }
            } message: { request in
                Text("\(request.agent?.rawValue ?? "") · \(workspace?.name ?? "")\n\(String(request.text.prefix(180)))")
            }
        }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                if agents.isEmpty || folders.isEmpty {
                    ContentUnavailableView {
                        Label("需要 Mac 授权",systemImage:"macbook.and.iphone")
                    } description: {
                        Text("在 Mac 的 Jarvis Island 设置中打开「随身工作台」，点「启用随身工作台」。请确认已安装并登录所选客户端。")
                    }.tile()
                } else {
                    if let source {
                        Label("新会话仅带入 \(source) 的这条指令。请核对 Agent 和工作目录，历史消息和附件不会转发。",systemImage:"doc.on.doc")
                            .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("copyNotice")
                    }
                    Text("选择 Agent").font(.headline)
                    VStack(spacing:0) {
                        ForEach(TaskAgent.allCases) { item in
                            Button {
                                agent = item
                            } label: {
                                HStack(spacing:12) {
                                    AgentMark(agent:item.rawValue)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(item.rawValue).font(.headline).foregroundStyle(.primary)
                                        Text(subtitle(item)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selected == item {
                                        Image(systemName:"checkmark.circle.fill").font(.title3).foregroundStyle(Color.jarvis)
                                    } else { Image(systemName:"circle").font(.title3).foregroundStyle(.tertiary) }
                                }.contentShape(Rectangle()).padding(.vertical,11)
                            }.buttonStyle(.plain).disabled(!agents.contains(item)).opacity(agents.contains(item) ? 1 : 0.53)
                                .accessibilityIdentifier("agent-" + item.key)
                            if item != TaskAgent.allCases.last { Divider().padding(.leading,53) }
                        }
                    }.padding(.horizontal,15).tile(0)
                    Menu {
                        ForEach(folders) { folder in
                            Button {
                                project = folder.id
                            } label: {
                                if folder.id == workspace?.id { Label(folder.name,systemImage:"checkmark") }
                                else { Text(folder.name) }
                            }
                        }
                    } label: {
                        HStack(spacing:10) {
                            Image(systemName:"folder").foregroundStyle(Color.jarvis)
                            Text("工作目录").foregroundStyle(.primary)
                            Spacer()
                            Text(workspace?.name ?? "重新选择").foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName:"chevron.up.chevron.down").font(.caption)
                        }.tile()
                    }.accessibilityIdentifier("workspace")
                    VStack(alignment:.leading,spacing:10) {
                        TextField("今天想让它做什么？",text:$text,axis:.vertical)
                            .lineLimit(3...10).focused($focused).accessibilityIdentifier("newInstruction").id("input")
                        Divider()
                        HStack {
                            Text("由 Mac 执行").foregroundStyle(.secondary)
                            Spacer()
                            Text("\(text.utf8.count) / 6000 B").monospacedDigit()
                                .foregroundStyle(text.utf8.count > 6000 ? Color.red : .secondary)
                        }.font(.caption)
                    }.tile()
                    Text("使用 Mac 上的登录状态和额度。Agent 可能更改项目文件。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !problem.isEmpty { Text(problem).font(.callout).foregroundStyle(.red) }
            }.padding(18).frame(maxWidth:680)
        }
    }

    @ViewBuilder private var submitButton: some View {
        if !agents.isEmpty && !folders.isEmpty {
            Button { pending = action } label: {
                HStack(spacing:8) {
                    if submitting { ProgressView().tint(.white) }
                    else { Image(systemName:"arrow.up.circle.fill") }
                    Text(submitting ? "等待 Mac 确认…" : "发送给 " + (selected?.rawValue ?? "Mac"))
                }.font(.headline).frame(maxWidth:.infinity).padding(.vertical,6)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(submitting || !store.online || !store.running.isEmpty || action == nil)
                .accessibilityIdentifier("submitTask")
                .padding(.horizontal,18).padding(.vertical,10).frame(maxWidth:680)
                .frame(maxWidth:.infinity).background(.bar)
        }
    }

    private func subtitle(_ item: TaskAgent) -> String {
        guard agents.contains(item) else { return "Mac 未检测到运行程序" }
        switch item {
        case .codex: return "Codex App Server"
        case .workbuddy: return "WorkBuddy 内置客户端"
        case .antigravity: return "反重力 · agy"
        }
    }

    private func submit(_ request: MobileAction) {
        guard !submitting else { return }
        focused = false
        submitting = true
        problem = ""
        Task {
            let receipt = await store.runAction(request,announce:false)
            submitting = false
            if receipt.ok, let id = receipt.conversation { opened(id) }
            else { problem = receipt.message }
        }
    }
}
