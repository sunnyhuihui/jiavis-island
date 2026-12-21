import SwiftUI
import WatchKit

private extension WristEvent {
    var tint: Color {
        if let result { return result == .allowed ? .mint : .gray }
        switch kind {
        case .approval, .attention: return .orange
        case .failed: return .pink
        case .completed: return .mint
        case .test: return .cyan
        }
    }
    var icon: String {
        if let result { return result == .allowed ? "checkmark.circle.fill" : "minus.circle.fill" }
        switch kind {
        case .approval: return "hand.raised.fill"
        case .attention: return "desktopcomputer"
        case .failed: return "exclamationmark.triangle.fill"
        case .completed: return "checkmark.circle.fill"
        case .test: return "bell.fill"
        }
    }
}

struct Duo: View {
    let width: CGFloat
    var body: some View {
        Image("Duo").resizable().scaledToFit().frame(width:width,height:width*2/3).accessibilityHidden(true)
    }
}

struct InboxView: View {
    @ObservedObject var store: WatchStore
    private var title: String {
        if store.mode == .demo { return "体验" }
        if store.mode == .nearby || store.mode == .cloud { return store.title }
        return "Jarvis"
    }
    var body: some View {
        ScrollView {
            VStack(spacing:7) {
                if store.mode == .offline {
                    welcome
                } else if store.mode == .comparing {
                    compare
                } else if store.failed {
                    interrupted
                } else { inbox }
            }
            .padding(.horizontal,2)
            .padding(.bottom,6)
        }
        .frame(maxWidth:.infinity)
        .background(alignment:.top) {
            RadialGradient(colors:[Color(.sRGB,red:0.1,green:0.24,blue:0.26,opacity:0.60),.black],
                           center:.topLeading,startRadius:0,endRadius:200).ignoresSafeArea()
        }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.topBarLeading) {
                HStack(spacing:3) {
                    if store.mode != .offline { Duo(width:34) }
                    Text(title).font(.system(.footnote,design:.rounded,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.73)
                }
            }
        }
        .toolbarBackground(.hidden,for:.navigationBar)
    }

    private var welcome: some View {
        Group {
            let wide = WKInterfaceDevice.current().screenBounds.width >= 180
            Duo(width:wide ? 82 : 64)
            if wide {
                Text("抬腕处理任务").font(.subheadline.weight(.semibold)).minimumScaleFactor(0.8).lineLimit(1)
            }
            if !store.note.isEmpty { status }
            Button { store.path.append(.connect) } label: {
                Label("连接 Mac",systemImage:"desktopcomputer").font(.body.weight(.medium))
                    .frame(maxWidth:.infinity,minHeight:38).background(.mint,in:Capsule()).foregroundStyle(.black)
            }.buttonStyle(.plain).accessibilityIdentifier("connect")
            HStack(spacing:5) {
                welcomeAction("体验一下","practice") { store.practice() }
                welcomeAction("稍后提醒","reminder") { store.path.append(.reminders) }
            }
        }
    }

    private func welcomeAction(_ title: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Text(title).font(.footnote.weight(.medium)).lineLimit(2).minimumScaleFactor(0.82)
                .multilineTextAlignment(.center).padding(.horizontal,4)
                .frame(maxWidth:.infinity,minHeight:36)
                .background(.white.opacity(0.12),in:Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }

    private var compare: some View {
        Group {
            Text("与 Mac 核对").font(.headline)
            if !store.note.isEmpty { status }
            Text(store.peer?.comparison ?? "—").font(.system(size:27,weight:.bold,design:.rounded))
                .monospacedDigit().foregroundStyle(.mint).lineLimit(1).minimumScaleFactor(0.7)
                .privacySensitive().accessibilityIdentifier("code")
            Text("数字一致时，在 Mac 点「允许连接」。").font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("取消配对",role:.cancel) { Task { await store.disconnect() } }
        }
    }

    private var interrupted: some View {
        Group {
            Text(store.note).font(.footnote).multilineTextAlignment(.center)
                .fixedSize(horizontal:false,vertical:true)
            Button { Task { await store.retry() } } label: {
                if store.busy { ProgressView().controlSize(.small) }
                else { Label("重试连接",systemImage:"arrow.clockwise") }
            }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                .disabled(store.busy).accessibilityIdentifier("retry")
            disconnect
            Text("停留在此页会自动重试。").font(.caption2).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            reminders
        }
    }

    private var inbox: some View {
        let requests = store.events.filter { $0.kind == .approval && $0.result == nil }
        let recent = store.events.filter { $0.kind != .approval || $0.result != nil }
        return Group {
            if !store.note.isEmpty { status }
            ForEach(requests) { item in
                ApprovalCard(store:store,item:item)
            }
            if requests.isEmpty {
                if recent.isEmpty {
                    Duo(width:78)
                    Text(store.lastUpdate == nil && store.mode != .demo ? "正在同步…" : "暂无待办")
                        .font(.headline)
                } else {
                    HStack(spacing:3) {
                        Duo(width:40)
                        Text("暂无待确认").font(.subheadline.weight(.medium)).foregroundStyle(.mint)
                    }
                }
            }
            if !recent.isEmpty {
                Text("最近提醒").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.leading,8).padding(.top,4)
                ForEach(recent) { item in
                    HStack(spacing:7) {
                        Image(systemName:item.icon).foregroundStyle(item.tint).frame(width:18)
                        VStack(alignment:.leading,spacing:1) {
                            ViewThatFits(in:.horizontal) {
                                Text(item.project.isEmpty ? item.agent : "\(item.agent) · \(item.project)").fixedSize()
                                VStack(alignment:.leading,spacing:0) {
                                    Text(item.agent)
                                    if !item.project.isEmpty { Text(item.project).lineLimit(2) }
                                }
                            }.font(.caption.weight(.semibold))
                            HStack(spacing:5) {
                                Text(item.result?.title ?? item.kind.title).foregroundStyle(item.tint)
                                Text(item.created,style:.time).foregroundStyle(.secondary)
                            }.font(.caption2).minimumScaleFactor(0.84)
                        }
                        Spacer(minLength:0)
                    }
                    .padding(10).background(.white.opacity(0.085),in:RoundedRectangle(cornerRadius:17))
                    .accessibilityElement(children:.combine).privacySensitive()
                }
            }
            if store.mode == .demo {
                Button("再体验一次") { store.practice() }.accessibilityIdentifier("reset")
                Text("体验数据仅在表上显示。").font(.caption2).foregroundStyle(.secondary)
            } else {
                if let update = store.lastUpdate {
                    HStack(spacing:4) { Text("已更新"); Text(update,style:.time) }
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Button { Task { await store.refresh() } } label: { Label("刷新",systemImage:"arrow.clockwise") }
            }
            reminders
            disconnect
        }
    }

    private var disconnect: some View {
        Button(store.mode == .demo ? "退出体验" : "断开连接",role:.destructive) {
            Task { await store.disconnect() }
        }.disabled(store.busy || store.sending != nil).accessibilityIdentifier("disconnect")
    }

    private var reminders: some View {
        Button { store.path.append(.reminders) } label: { Label("稍后提醒",systemImage:"bell") }
            .accessibilityIdentifier("reminder")
    }

    private var status: some View {
        Text(store.note).font(.footnote.weight(.medium)).foregroundStyle(.mint).multilineTextAlignment(.center)
            .padding(.vertical,5).accessibilityIdentifier("status")
    }
}

private struct ApprovalCard: View {
    @ObservedObject var store: WatchStore
    let item: WristEvent
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:3) {
                Image(systemName:"hand.raised.fill").font(.caption2)
                Text("待确认").font(.caption.weight(.semibold))
                Spacer(minLength:0)
                Text(timerInterval:item.created...item.deadline,countsDown:true,showsHours:false)
                    .monospacedDigit().font(.caption2.weight(.medium))
                    .multilineTextAlignment(.trailing).frame(maxWidth:53)
            }.foregroundStyle(.orange)
            Text("\(item.agent) · \(item.project)").font(.footnote.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
            Text(item.summary).font(.system(.footnote,design:.monospaced)).foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("operation")
            if store.cloudPending.contains(item.id) || store.sending == item.id {
                HStack(spacing:5) {
                    ProgressView().controlSize(.small)
                    Text("等待 Mac 回执").font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity).frame(minHeight:35)
            } else {
                HStack(spacing:5) {
                    action("拒绝",.deny)
                    action("允许一次",.once)
                }.padding(.top,3).disabled(store.sending != nil)
            }
        }
        .padding(10).frame(maxWidth:.infinity,alignment:.leading)
        .background(LinearGradient(colors:[Color.orange.opacity(0.15),.white.opacity(0.06)],startPoint:.topLeading,endPoint:.bottomTrailing),
                    in:RoundedRectangle(cornerRadius:21))
        .overlay(RoundedRectangle(cornerRadius:21).strokeBorder(.orange.opacity(0.23)))
        .privacySensitive()
    }
    private func action(_ title: String, _ kind: WristChoice.Action) -> some View {
        Button { Task { await store.send(item,kind) } } label: {
            Text(title).font(.footnote.weight(.semibold)).minimumScaleFactor(0.76).lineLimit(1)
                .padding(.horizontal,kind == .deny ? 10 : 3)
                .frame(maxWidth:kind == .once ? .infinity : nil,minHeight:38)
                .background(kind == .deny ? Color.pink.opacity(0.18) : .mint,in:Capsule())
                .foregroundStyle(kind == .deny ? Color(red:1,green:0.62,blue:0.64) : .black)
                .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier(kind == .deny ? "deny" : "allow")
    }
}
