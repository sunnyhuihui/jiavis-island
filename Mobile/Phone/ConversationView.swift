import SwiftUI

struct ConversationView: View {
    @ObservedObject var store: MobileStore
    let id: UUID
    let opened: (UUID) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var text = ""
    @State private var pending: MobileAction?
    @State private var selected: MobileAsset?
    @State private var page = 0
    @State private var follow = true
    @State private var error = ""
    @State private var legacy = [MobileLine]()
    @State private var retry = 0
    @State private var separateTask = false
    @FocusState private var focused: Bool

    private var item: MobileTask? { store.frame?.tasks.first { ($0.conversation ?? $0.id) == id } }
    private var detail: MobileDetail? {
        guard store.frame?.canRead == true, let value = store.frame?.detail, value.conversation == id,
              (value.page ?? 0) == page else { return nil }
        return value
    }
    private var rows: [MobileLine] { detail?.lines ?? legacy }
    private var lastPrompt: String? { rows.last(where:{ $0.fromUser && !$0.text.isEmpty })?.text }
    private var observing: Bool {
        phase == .active && store.page == .tasks && store.frame?.canRead == true && item != nil
    }

    var body: some View {
        VStack(spacing:0) {
            if let task = item {
                header(task)
                Divider()
                if store.frame?.canRead == true { timeline(task) }
                else {
                    ContentUnavailableView("未开放会话详情",systemImage:"lock",description:Text("请在 Mac 的随身工作台允许同步对话。"))
                }
                composer(task)
            } else {
                ContentUnavailableView(store.offline ? "Mac 暂时离线" : "会话暂不可用",systemImage:"arrow.triangle.2.circlepath",
                    description:Text("等待新的同步结果，或返回工作台查看最新任务。"))
            }
        }
        .background(Color.paper).navigationTitle("会话详情").navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden,for:.tabBar)
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) {
                Button {
                    follow = true
                    page = 0
                    retry += 1
                } label: { Image(systemName:"arrow.clockwise") }
                .disabled(!store.online).accessibilityIdentifier("read").accessibilityLabel("重新同步")
            }
        }
        .task(id:"\(observing)-\(store.frame?.canPreview == true)-\(page)-\(retry)-\(id)") {
            guard observing else { return }
            if item?.conversation == nil {
                let reply = await store.runAction(MobileAction(.transcript,target:id),announce:false)
                if reply.ok && !Task.isCancelled { legacy = reply.lines }
            } else { await store.follow(id,page:page) }
        }
        .onChange(of:store.frame?.canRead) { _,canRead in
            if canRead != true { selected = nil; legacy = []; text = ""; pending = nil; separateTask = false }
        }
        .onChange(of:store.frame?.canPreview) { _,allowed in
            if allowed == false { selected = nil }
        }
        .sheet(item:$selected) { asset in AttachmentView(store:store,asset:asset) }
        .sheet(isPresented:$separateTask) {
            TaskComposer(store:store,source:item?.agent,prompt:lastPrompt ?? "") { next in
                separateTask = false
                opened(next)
            }
        }
        .alert(pending?.kind == .interrupt ? "停止当前轮次？" : pending?.kind == .resume ? "继续原会话？" : "将指引发送到 Mac？",
               isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),presenting:pending) { action in
            Button("取消",role:.cancel) {}
            if action.kind == .interrupt { Button("请求停止",role:.destructive) { submit(action) } }
            else { Button("确认发送") { submit(action) } }
        } message: { action in
            if action.kind != .interrupt { Text(String(action.text.prefix(180))) }
        }
    }

    private func header(_ task: MobileTask) -> some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:12) {
                AgentMark(agent:task.agent)
                VStack(alignment:.leading,spacing:4) {
                    Text(task.title).font(.headline).lineLimit(2)
                    Text([task.agent,task.project].filter{ !$0.isEmpty }.joined(separator:" · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:0)
                Text(task.label).font(.caption.bold()).foregroundStyle(task.color)
                    .padding(.horizontal,9).padding(.vertical,5).background(task.color.opacity(0.11),in:Capsule())
            }
            if task.state == "waiting" {
                Button("前往提醒核对请求") { store.page = .inbox }.font(.subheadline)
            } else if task.state == "working" {
                Label(detail?.live == true ? (task.status ?? "实时输出") : "跟随客户端更新",systemImage:"waveform")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.jarvis)
            } else if let status = task.status, task.state == "failed" {
                Text(status).font(.footnote).foregroundStyle(.red)
            }
        }.padding(.horizontal,18).padding(.vertical,13).background(Color.tile)
    }

    private func timeline(_ task: MobileTask) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:18) {
                    if detail?.hasEarlier == true && page < 11 {
                        Button("查看更早消息") { follow = false; page += 1 }
                            .font(.subheadline.weight(.medium)).frame(maxWidth:.infinity)
                    }
                    if rows.isEmpty {
                        if !store.readingError.isEmpty {
                            Text(store.readingError).foregroundStyle(.secondary)
                        } else if detail == nil && item?.conversation != nil {
                            ProgressView("正在连接会话…").frame(maxWidth:.infinity).padding(.vertical,40)
                        } else {
                            ContentUnavailableView("暂无公开消息",systemImage:"text.bubble",
                                description:Text("客户端写出输入或回复后会自动显示。"))
                        }
                    }
                    ForEach(Array(rows.enumerated()),id:\.offset) { _,line in
                        ConversationLine(line:line,agent:task.agent,files:detail?.files == true) { selected = $0 }
                    }
                    Color.clear.frame(height:2).id("end")
                }.padding(.horizontal,16).padding(.vertical,16).frame(maxWidth:720)
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance:14).onChanged { value in
                if value.translation.height > 10 { follow = false }
            })
            .onChange(of:rows,initial:true) { _,_ in
                if follow { DispatchQueue.main.async { reader.scrollTo("end",anchor:.bottom) } }
            }
            .onChange(of:focused) { _,active in
                if active && follow { withAnimation { reader.scrollTo("end",anchor:.bottom) } }
            }
            .overlay(alignment:.bottom) {
                if !follow {
                    Button {
                        follow = true
                        page = 0
                        reader.scrollTo("end",anchor:.bottom)
                    } label: {
                        Label("回到最新",systemImage:"arrow.down").font(.footnote.weight(.medium))
                            .padding(.vertical,9).padding(.horizontal,14).background(.regularMaterial,in:Capsule()).shadow(radius:2)
                    }.padding(.bottom,10)
                }
            }
        }
    }

    @ViewBuilder private func composer(_ task: MobileTask) -> some View {
        let resume = task.canContinue == true
        let editable = task.controllable || resume
        let canStop = task.canStop ?? task.controllable
        if editable || canStop {
            let draft = MobileAction(resume ? .resume : .steer,target:task.id,text:text)
            VStack(alignment:.leading,spacing:9) {
                if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
                if resume {
                    HStack {
                        Label("继续此会话",systemImage:"arrow.turn.down.right").foregroundStyle(Color.jarvis)
                        Spacer()
                        if let lastPrompt, text.isEmpty, !lastPrompt.hasPrefix("…\n") {
                            Button("编辑上次指令") { text = lastPrompt; focused = true }.accessibilityIdentifier("reusePrompt")
                        }
                    }.font(.footnote.weight(.medium))
                }
                HStack(alignment:.bottom,spacing:12) {
                    if canStop {
                        Button {
                            pending = MobileAction(.interrupt,target:task.id)
                        } label: {
                            Image(systemName:"stop.fill").font(.system(size:15,weight:.bold)).foregroundStyle(.red)
                                .frame(width:41,height:41).background(.red.opacity(0.1),in:Circle())
                        }.accessibilityIdentifier("stop").accessibilityLabel("请求停止")
                    }
                    if editable {
                        TextField(resume ? "给这条会话下发新指令…" : "补充指引…",text:$text,axis:.vertical)
                            .lineLimit(1...6).padding(.horizontal,14).padding(.vertical,11)
                            .background(Color.paper,in:RoundedRectangle(cornerRadius:18))
                            .accessibilityIdentifier("instruction").focused($focused)
                        Button {
                            pending = draft
                            focused = false
                        } label: {
                            Image(systemName:"arrow.up.circle.fill").font(.system(size:38)).foregroundStyle(draft.valid() ? Color.jarvis : .secondary)
                        }.disabled(!draft.valid()).accessibilityIdentifier("send").accessibilityLabel(resume ? "继续任务" : "发送指引")
                    } else { Text("执行中，可停止本次任务").foregroundStyle(.secondary).font(.footnote).padding(.bottom,12) }
                }
                if !text.isEmpty && !draft.valid() { Text("请输入有效指令，最多 \(resume ? 6000 : 2048) 字节。").font(.caption).foregroundStyle(.red) }
            }.padding(.horizontal,15).padding(.vertical,11).background(Color.tile)
                .disabled(!store.running.isEmpty || !store.online)
        } else if task.state == "completed" || task.state == "failed" {
            VStack(spacing:8) {
                if store.frame?.agents == nil {
                    Text("在 Mac 随身工作台允许发起和继续任务后，即可续接支持的会话。")
                } else {
                    Text("此会话无法原地续接，可编辑指令后另开会话。")
                    Button(lastPrompt == nil ? "另开会话" : "用这条指令新建任务") { separateTask = true }
                        .buttonStyle(.bordered).disabled(!store.online).accessibilityIdentifier("copyIntoTask")
                }
            }.font(.footnote).foregroundStyle(.secondary).padding(12).frame(maxWidth:.infinity).background(Color.tile)
        }
    }

    private func submit(_ action: MobileAction) {
        guard item?.id == action.target else { error = "轮次已变化，未发送。"; return }
        error = ""
        Task {
            let result = await store.runAction(action)
            if result.ok {
                if text == action.text { text = "" }
                follow = true
                page = 0
            } else { error = result.message }
        }
    }
}
