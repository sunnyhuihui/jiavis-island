import SwiftUI
import WatchConnectivity

extension Color {
    static let jarvis = Color(uiColor:UIColor { $0.userInterfaceStyle == .dark ?
        UIColor(red:0.35,green:0.94,blue:0.79,alpha:1) : UIColor(red:0.02,green:0.43,blue:0.36,alpha:1) })
    static let lime = Color(red:0.47,green:0.96,blue:0.81)
    static let paper = Color(uiColor:.systemGroupedBackground)
    static let tile = Color(uiColor:.secondarySystemGroupedBackground)
    static let amber = Color(uiColor:UIColor { $0.userInterfaceStyle == .dark ? .systemOrange :
        UIColor(red:0.72,green:0.31,blue:0.04,alpha:1) })
}

extension MobileTask {
    var label: String {
        switch state {
        case "working": return "进行中"
        case "waiting": return "待确认"
        case "completed": return "已完成"
        case "failed": return "出错"
        default: return "空闲"
        }
    }
    var color: Color {
        switch state {
        case "working": return .jarvis
        case "waiting": return .amber
        case "completed": return .blue
        case "failed": return .red
        default: return .secondary
        }
    }
}

struct AgentMark: View {
    let agent: String
    private var asset: String {
        switch agent.lowercased() {
        case "claude code": return "claude"
        case "gemini cli": return "gemini"
        default: return agent.lowercased().replacingOccurrences(of:" ",with:"")
        }
    }
    var body: some View {
        Group {
            if agent == "Antigravity" {
                Image(systemName:"mountain.2.fill").font(.system(size:24,weight:.black))
                    .foregroundStyle(LinearGradient(colors:[.purple,.blue,.mint],startPoint:.topLeading,endPoint:.bottomTrailing))
            } else if let icon = UIImage(named:asset) {
                Image(uiImage:icon).resizable().scaledToFit().padding(7)
            } else { Image(systemName:"terminal.fill").foregroundStyle(.teal) }
        }.frame(width:41,height:41).background(.white,in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).stroke(.black.opacity(0.05)))
            .accessibilityHidden(true)
    }
}

extension View {
    func tile(_ padding: CGFloat = 16) -> some View {
        self.padding(padding).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.tile,in:RoundedRectangle(cornerRadius:21,style:.continuous))
    }
}

struct Workbench: View {
    @ObservedObject var store: MobileStore
    private var waitCount: Int {
        store.frame?.events.filter{ $0.canRespond(at:Date()) }.count ?? 0
    }
    var body: some View {
        TabView(selection:$store.page) {
            NavigationStack { Dashboard(store:store) }
                .tabItem { Label("会话",systemImage:"waveform") }.tag(MobileStore.Page.tasks)
            NavigationStack { Inbox(store:store) }
                .tabItem { Label("提醒",systemImage:"bell") }.tag(MobileStore.Page.inbox).badge(waitCount)
            NavigationStack { Computer(store:store) }
                .tabItem { Label("Mac",systemImage:"macbook") }.tag(MobileStore.Page.mac)
            NavigationStack { SettingsScreen(store:store) }
                .tabItem { Label("设置",systemImage:"gearshape") }.tag(MobileStore.Page.settings)
        }
    }
}

private struct Dashboard: View {
    @ObservedObject var store: MobileStore
    @State private var liveOnly = false
    @State private var composing = false
    @State private var selected: UUID?
    private var tasks: [MobileTask] { store.frame?.tasks ?? [] }
    private var visible: [MobileTask] { tasks.filter { !liveOnly || ["working","waiting"].contains($0.state) } }
    private var working: Int { tasks.filter{$0.state == "working"}.count }
    private var waiting: Int { max(tasks.filter{$0.state == "waiting"}.count,store.frame?.events.filter{$0.canRespond(at:Date())}.count ?? 0) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                overview
                if let quotas = store.frame?.quota, !quotas.isEmpty {
                    HStack {
                        Text("剩余额度").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        ForEach(Array(quotas.enumerated()),id:\.offset) { _, value in
                            Text(value).font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(Color.jarvis)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }.tile(14)
                }
                HStack {
                    Text(liveOnly ? "活跃会话" : "全部会话").font(.title3.bold())
                    Text(String(visible.count)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button { liveOnly.toggle() } label: {
                        Label(liveOnly ? "显示全部" : "只看活跃",systemImage:liveOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .font(.footnote.weight(.medium)).frame(minHeight:36)
                    }.accessibilityIdentifier("filter")
                }.padding(.horizontal,3)
                if visible.isEmpty {
                    ContentUnavailableView(store.offline ? "等待 Mac 上线" : "暂时没有会话",
                        systemImage:store.offline ? "wifi.exclamationmark" : "bubble.left.and.text.bubble.right",
                        description:Text(store.offline ? "确认 Mac 已联网并正在运行 Jarvis Island。" : "接入的任务会出现在这里。"))
                        .tile()
                } else {
                    VStack(spacing:0) {
                        ForEach(visible) { task in
                            Button { selected = task.conversation ?? task.id } label: {
                                TaskRow(task:task)
                            }.buttonStyle(.plain).accessibilityIdentifier("task-"+task.agent)
                            if task.id != visible.last?.id { Divider().padding(.leading,55) }
                        }
                    }.padding(.horizontal,15).tile(0)
                }
            }.padding(.horizontal,18).padding(.vertical,12).frame(maxWidth:680)
        }
        .background(Color.paper).navigationTitle("工作台")
        .navigationDestination(item:$selected) { id in
            ConversationView(store:store,id:id) { selected = $0 }.id(id)
        }
        .sheet(isPresented:$composing) {
            TaskComposer(store:store) { id in composing = false; selected = id }
        }
        .refreshable { await store.refresh() }
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                Button { composing = true } label: { Image(systemName:"square.and.pencil") }
                    .accessibilityLabel("发起任务").accessibilityIdentifier("newTask")
                Button { Task { await store.refresh() } } label: {
                    Image(systemName:"arrow.clockwise").font(.body.weight(.medium))
                }.accessibilityLabel("刷新").disabled(store.demo)
            }
        }
    }

    private var overview: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Circle().fill(store.online ? Color.lime : .orange).frame(width:7,height:7)
                Text(store.demo ? "演示模式" : (store.online ? "Mac 已连接" : "等待同步"))
                    .font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.85))
                Spacer()
                Image(systemName:store.online ? "lock.shield.fill":"wifi.exclamationmark")
                    .foregroundStyle(.white.opacity(0.62))
            }
            HStack(alignment:.bottom,spacing:18) {
                summary(working,"进行中",.lime)
                Button { store.page = .inbox } label: {
                    summary(waiting,"待确认",waiting > 0 ? Color(red:1,green:0.77,blue:0.47) : .white)
                }.buttonStyle(.plain).accessibilityIdentifier("inboxShortcut")
                Spacer(minLength:0)
                Image("Jarvis01").resizable().scaledToFit().frame(width:100,height:70).accessibilityHidden(true)
            }
        }
        .padding(21)
        .background {
            ZStack {
                LinearGradient(colors:[Color(red:0.052,green:0.093,blue:0.145),Color(red:0.067,green:0.18,blue:0.205)],
                               startPoint:.topLeading,endPoint:.bottomTrailing)
                RadialGradient(colors:[Color.lime.opacity(0.19),.clear],center:.bottomTrailing,startRadius:0,endRadius:180)
            }.clipShape(RoundedRectangle(cornerRadius:26,style:.continuous))
        }
    }
    private func summary(_ value: Int,_ name: String,_ color: Color) -> some View {
        VStack(alignment:.leading,spacing:2) {
            Text(String(value)).font(.system(size:40,weight:.semibold,design:.rounded).monospacedDigit())
                .foregroundStyle(color).contentTransition(.numericText())
            Text(name).font(.subheadline).foregroundStyle(.white.opacity(0.77))
        }
    }
}

private struct TaskRow: View {
    let task: MobileTask
    var body: some View {
        HStack(spacing:12) {
            AgentMark(agent:task.agent)
            VStack(alignment:.leading,spacing:6) {
                Text(task.title).font(.body.weight(.semibold)).lineLimit(2)
                Text([task.agent,task.project].filter{!$0.isEmpty}.joined(separator:" · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading)
            VStack(alignment:.trailing,spacing:5) {
                Text(task.label).font(.caption.weight(.semibold)).foregroundStyle(task.color)
                if ["working","waiting"].contains(task.state) {
                    Text(task.since,style:.timer).font(.caption.monospacedDigit()).lineLimit(1).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing).frame(width:64)
                } else {
                    Text(task.since,style:.time).font(.caption).foregroundStyle(.secondary)
                }
            }
            Image(systemName:"chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
        }.padding(.vertical,17).contentShape(Rectangle())
    }
}

private struct Inbox: View {
    @ObservedObject var store: MobileStore
    @State private var approval: WristEvent?
    var body: some View {
        TimelineView(.periodic(from:.now,by:2)) { context in
            let events = WristEvent.visible(store.frame?.events ?? [],at:context.date)
            ScrollView {
                LazyVStack(spacing:14) {
                    if events.isEmpty {
                        ContentUnavailableView("没有新提醒",systemImage:"checkmark.circle",description:Text("审批、完成和错误提醒会显示在这里。"))
                    }
                    ForEach(events) { event in
                        VStack(alignment:.leading,spacing:14) {
                            HStack(spacing:12) {
                                AgentMark(agent:event.agent)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(event.result?.title ?? event.kind.title).font(.headline)
                                        .foregroundStyle(event.canRespond(at:context.date) ? Color.amber : Color.primary)
                                    Text([event.agent,event.project].filter{!$0.isEmpty}.joined(separator:" · ")).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(event.created,style:.time).font(.caption).foregroundStyle(.secondary)
                            }
                            if !event.summary.isEmpty {
                                Text(event.summary).font(.system(.callout,design:.monospaced)).padding(12)
                                    .frame(maxWidth:.infinity,alignment:.leading).background(Color.paper,in:RoundedRectangle(cornerRadius:12))
                            }
                            if event.canRespond(at:context.date) && store.frame?.canAnswer == true {
                                HStack {
                                    Button("拒绝",role:.destructive) { decide(event,false) }.buttonStyle(.bordered)
                                        .accessibilityIdentifier("deny")
                                    Spacer()
                                    Button("允许一次") { approval = event }.buttonStyle(.borderedProminent)
                                        .accessibilityIdentifier("allow")
                                }.disabled(!store.online || !store.running.isEmpty)
                            }
                        }.tile()
                    }
                }.padding(18)
            }.refreshable { await store.refresh() }
        }.background(Color.paper).navigationTitle("提醒")
            .alert("允许这一次操作？",isPresented:Binding(get:{approval != nil},set:{if !$0 {approval = nil}}),presenting:approval) { event in
                Button("取消",role:.cancel) {}
                Button("确认允许") { decide(event,true) }.accessibilityIdentifier("approveOnce")
            } message: { Text($0.project+" · "+$0.summary) }
    }
    private func decide(_ event: WristEvent,_ accept: Bool) {
        guard event.canRespond(at:Date()) else { store.say("请求已过期"); return }
        Task { _ = await store.runAction(MobileAction(accept ? .approve : .deny,target:event.id)) }
    }
}

private struct Computer: View {
    @ObservedObject var store: MobileStore
    @State private var selected: MobileShortcut?
    var body: some View {
        List {
            Section {
                HStack {
                    Label(store.online ? "Mac 在线" : "等待连接",systemImage:"macbook")
                    Spacer()
                    Button("测试连接") { Task { _ = await store.runAction(MobileAction(.ping)) } }
                        .accessibilityIdentifier("ping")
                }
            }
            if let frame = store.frame, frame.canLaunch {
                ForEach([false,true],id:\.self) { shelf in
                    let items = frame.shortcuts.filter { $0.key.isEmpty == shelf }
                    if !items.isEmpty {
                        Section(shelf ? "暂存引用" : "Mac 快捷启动") {
                            ForEach(items) { item in
                                Button { selected = item } label: {
                                    HStack {
                                        Image(systemName:icon(item)).frame(width:27)
                                        Text(item.title).foregroundStyle(.primary)
                                        Spacer()
                                        if !item.key.isEmpty { Text(item.key).font(.subheadline.monospaced().bold()).foregroundStyle(.secondary) }
                                        Image(systemName:"arrow.up.forward").font(.caption).foregroundStyle(.secondary)
                                    }
                                }.accessibilityIdentifier("shortcut-"+item.key)
                            }
                        }
                    }
                }
                Text("应用和网页在 Mac 打开，文件与文件夹在访达中定位。手机不会下载文件。").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("要使用 Mac 上的快捷方式，请在 Mac 的 iPhone 配对页授权后重新连接。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.navigationTitle("Mac").disabled(!store.online || !store.running.isEmpty)
            .alert("在 Mac 上操作？",isPresented:Binding(get:{selected != nil},set:{if !$0 {selected = nil}}),presenting:selected) { item in
                Button("取消",role:.cancel) {}
                Button("继续") { Task { _ = await store.runAction(MobileAction(.launch,target:item.id)) } }
            } message: { Text($0.kind+" · "+$0.title) }
    }
    private func icon(_ item: MobileShortcut) -> String {
        switch item.kind {
        case "应用":return "app"
        case "网页":return "globe"
        case "文件夹":return "folder"
        default:return "doc"
        }
    }
}

private struct SettingsScreen: View {
    @ObservedObject var watch = PhoneWatch.shared
    @ObservedObject var store: MobileStore
    @State private var leaving = false
    var body: some View {
        Form {
            Section {
                HStack(spacing:14) {
                    Image("Jarvis01").resizable().scaledToFit().frame(width:65,height:50)
                    VStack(alignment:.leading,spacing:4) {
                        Text("Jarvis").font(.headline)
                        Text(store.demo ? "演示模式 · 不会操作电脑" : (store.online ? "已连接 · 设备间加密" : "Mac 暂时离线"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical,6)
            }
            Section {
                Toggle("显示灵动岛与锁屏进度",isOn:$store.live).accessibilityIdentifier("live")
            } footer: {
                Text(IslandController.supported ? "只显示任务数和耗时。关闭后立即结束实时活动。" : "请在系统设置中允许实时活动。受支持的机型还会在灵动岛显示。")
            }
            Section("任务提醒") {
                Toggle("后台通知",isOn:Binding(get:{ store.wantsPush },set:{ enabled in Task { await store.enablePush(enabled) } }))
                    .disabled(!store.pushBuild || store.demo)
                Text(store.pushBuild ? store.notifications : "当前签名未启用 Apple 推送。打开应用时同步任务。")
                    .font(.footnote).foregroundStyle(.secondary)
                Label("Apple Watch 随行",systemImage:"applewatch")
                Text(watch.summary).font(.subheadline.weight(.medium)).foregroundStyle(Color.jarvis)
                Text("打开「Jarvis 随行」查看正在运行和最近的任务，点右上角刷新。通过已配对的 iPhone 中转，无需手表单独联网。手机 App 被强制退出后请先重新打开。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button(store.demo ? "结束体验" : "断开并撤销配对",role:.destructive) {
                    if store.demo { Task { await store.unpair() } } else { leaving = true }
                }.accessibilityIdentifier("disconnect")
            }
        }.navigationTitle("设置")
            .alert("断开这台 Mac？",isPresented:$leaving) {
                Button("取消",role:.cancel) {}
                Button("撤销配对",role:.destructive) { Task { await store.unpair() } }
            } message: { Text("将移除手机上的密钥并停止接收后续任务。") }
    }
}
