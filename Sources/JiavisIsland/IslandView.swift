import AppKit
import SwiftUI
import IslandCore

struct IslandShape: Shape {
    var radius: CGFloat
    func path(in r: CGRect) -> Path {
        let ear: CGFloat = 10
        let bottom = min(radius, r.height * 0.54)
        let right = r.width - ear
        var p = Path()
        p.move(to:.zero)
        p.addLine(to:CGPoint(x:r.width,y:0))
        p.addQuadCurve(to:CGPoint(x:right,y:ear),control:CGPoint(x:right,y:0))
        p.addLine(to:CGPoint(x:right,y:r.height-bottom))
        p.addQuadCurve(to:CGPoint(x:right-bottom,y:r.height),control:CGPoint(x:right,y:r.height))
        p.addLine(to:CGPoint(x:ear+bottom,y:r.height))
        p.addQuadCurve(to:CGPoint(x:ear,y:r.height-bottom),control:CGPoint(x:ear,y:r.height))
        p.addLine(to:CGPoint(x:ear,y:ear))
        p.addQuadCurve(to:.zero,control:CGPoint(x:ear,y:0))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    @Environment(\.colorScheme) private var scheme
    @State private var dropping = false
    private var shape: IslandShape { IslandShape(radius: model.expanded ? 26 : 15) }

    var body: some View {
        VStack(spacing: 0) {
            crown.frame(height: model.top).background(Color.black).environment(\.colorScheme,.dark)
            if model.expanded, let item = model.focused, !model.hideProjects {
                SessionDetail(model:model,item:item).id(item.id)
            } else if model.expanded {
                HStack(spacing: 6) {
                    ForEach(Tab.allCases, id: \.self) { tab in
                        Button { model.tab = tab } label: {
                            HStack(spacing: 6) {
                                Image(systemName: tab == .activity ? "waveform" : "tray.full")
                                Text(tab.rawValue)
                                let count = tab == .activity ? model.visible.count : model.shelf.count
                                if count > 0 {
                                    Text("\(count)").font(.system(size: 11, weight: .medium, design: .rounded))
                                        .monospacedDigit().foregroundStyle(model.tab == tab ? Color.jade : Color.muted)
                                }
                            }.font(.system(size: 13, weight: .semibold)).padding(.horizontal, 11).frame(height: 30)
                                .foregroundStyle(model.tab == tab ? Color.letters : Color.muted)
                                .background(model.tab == tab ? Color.wash : .clear, in: Capsule())
                                .contentShape(Capsule())
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                    if model.tab == .activity {
                        IconButton("arrow.clockwise", "刷新会话") { model.refresh() }
                        IconButton("line.3.horizontal.decrease.circle", model.onlyLive ? "显示全部会话" : "只看进行中和待确认", selected: model.onlyLive) { model.onlyLive.toggle() }
                    } else {
                        IconButton("doc.on.clipboard", "从剪贴板添加文件或网址") { model.pasteFiles() }
                        IconButton("plus", "添加文件或文件夹") { model.chooseFiles() }
                    }
                    if model.launcherEnabled {
                        IconButton("keyboard", "快速启动") { model.openLauncher() }
                    }
                }.padding(.horizontal, 24).frame(height: 48)
                Divider().overlay(Color.line).padding(.horizontal, 20)
                if model.tab == .activity { ActivityList(model: model) }
                else { ShelfList(model: model).padding(.horizontal,9) }
            } else if let hint = model.introduction {
                Button {
                    if model.launcherEnabled { model.openLauncher() }
                    else { model.show(.activity, true) }
                } label: {
                    HStack(spacing: 10) {
                        if model.launcherEnabled {
                            KeyHint(hint)
                            Text("打开启动器").fontWeight(.medium)
                        } else {
                            Label(hint, systemImage: "waveform").fontWeight(.medium)
                        }
                        Spacer()
                        Image(systemName: "tray.and.arrow.down").foregroundStyle(Color.lavender)
                        Text("拖文件到刘海暂存").foregroundStyle(Color.muted)
                    }.font(.system(size: 13)).padding(.horizontal, 23)
                        .frame(height: 58).contentShape(Rectangle())
                }.buttonStyle(.plain)
            } else if let item = model.toast {
                Button { model.notice(item) } label: {
                    HStack(spacing: 12) {
                        ProviderLogo(book:model.artwork,provider:item.provider,size:30)
                        Text(item.provider).fontWeight(.semibold)
                        if !model.hideProjects { Text(item.project).foregroundStyle(Color.muted).truncationMode(.middle) }
                        Spacer()
                        Text(item.state == .waiting ? "去处理" : item.state.label).foregroundStyle(item.state.color)
                        Image(systemName: "arrow.up.right").foregroundStyle(Color.muted)
                    }.font(.system(size: 13)).lineLimit(1).padding(.horizontal, 22)
                        .frame(height: 58).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .frame(width: model.width, height: model.height, alignment: .top)
        .background(Color.ink)
        .clipShape(shape)
        .overlay(shape.stroke(dropping ? Color.jade : Color.line,
                              lineWidth: dropping ? 3 : 1))
        .overlay(alignment: .bottom) {
            if let error = model.error, model.expanded {
                Text(error).font(.system(size: 12)).foregroundStyle(Color.ink)
                    .padding(.horizontal, 12).padding(.vertical, 8).background(Color.amber, in: Capsule()).padding(10)
            }
        }
        .onDrop(of: DropReader.types, isTargeted: $dropping) { providers in
            DropReader.read(providers) { result in
                switch result {
                case .success(let target): model.add(target)
                case .failure(let error): model.show(.shelf, true); model.report(error.localizedDescription)
                }
            }
            return !providers.isEmpty
        }
        .foregroundStyle(Color.letters).tint(.jade)
    }

    private var otherRequest: AgentRequest? {
        guard model.expanded, !model.hideProjects else { return nil }
        return model.pending.first { $0.session.id != model.focused?.id }
    }

    private var crown: some View {
        HStack(spacing: 0) {
            Button {
                if let otherRequest { model.openSession(otherRequest.session) }
                else if model.expanded && model.locked && model.tab == .activity { model.close() }
                else { model.show(.activity, true) }
            } label: {
                HStack(spacing: 5) {
                    if model.expanded {
                        if otherRequest != nil {
                            Label("\(model.pending.count) 待确认",systemImage:"hand.raised.fill").foregroundStyle(Color.amber)
                        } else {
                            Text("jiavis-island").foregroundStyle(.white)
                                .font(.system(size:12,weight:.semibold,design:.rounded))
                        }
                    } else {
                        let active = model.working + model.waiting
                        if model.showFaces {
                            CrownFaces(model:model).environment(\.colorScheme,scheme)
                                .padding(.leading,active > 0 ? 4 : 0)
                        } else if active == 0 {
                            Color.clear.frame(width:16,height:16)
                        }
                        if active > 0 {
                            let n = model.waiting > 0 ? model.waiting : active
                            Text(n > 99 ? "99+" : String(n))
                                .font(.system(size:10,weight:.semibold,design:.rounded))
                                .foregroundStyle(model.waiting > 0 ? .black : .white)
                                .frame(minWidth:14,minHeight:14)
                                .background(model.waiting > 0 ? Color.amber : .clear,in:Capsule())
                                .minimumScaleFactor(0.7).frame(maxWidth:17)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain).help("会话 · \(model.working) 进行中，\(model.waiting) 待确认")
            Color.clear.frame(width: model.cutout).contentShape(Rectangle()).onTapGesture {
                if model.expanded && model.locked { model.close() } else { model.show(model.tab, true) }
            }
            if model.expanded {
                HStack(spacing: 3) {
                    IconButton(model.locked ? "pin.fill" : "pin", model.locked ? "取消固定" : "固定面板",
                               selected: model.locked) { model.locked.toggle() }
                    Button { model.openSettings() } label: {
                        if model.showFaces {
                            Mascot(book:model.artwork,size:min(model.top-1,27),
                                   active:model.animate && (model.working > 0 || model.waiting > 0),
                                   expression:model.waiting > 0 ? .wait : .work)
                                .environment(\.colorScheme,scheme)
                                .overlay(alignment:.bottomTrailing) {
                                    Image(systemName:"gearshape.fill").font(.system(size:8)).foregroundStyle(.white)
                                        .padding(1).background(.black,in:Circle()).offset(x:3,y:1)
                                }.contentShape(Rectangle())
                        } else {
                            Image(systemName:"gearshape").frame(width:25,height:24).contentShape(Rectangle())
                        }
                    }.buttonStyle(.plain).help("设置").accessibilityLabel("设置")
                    IconButton("chevron.up", "收起") { model.close() }
                }.frame(maxWidth: .infinity)
            } else {
                Button { model.show(.shelf, true) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.shelf.isEmpty ? "tray" : "tray.full.fill")
                            .foregroundStyle(model.shelf.isEmpty ? Color.muted : Color.lavender)
                        if !model.shelf.isEmpty {
                            Text("\(model.shelf.count)").foregroundStyle(Color.lavender)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain).help("暂存区 · 拖文件到这里")
            }
        }.padding(.horizontal,10).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
    }
}

private struct ActivityList: View {
    @ObservedObject var model: IslandModel
    var body: some View {
        VStack(spacing: 0) {
            if model.visible.isEmpty {
                VStack(spacing: 11) {
                    Image(systemName: "waveform").font(.system(size: 33)).foregroundStyle(Color.jade)
                    Text(model.onlyLive ? "当前没有活跃会话" : "等待新会话").font(.system(size: 16, weight: .semibold))
                    Text("在设置中选择要跟踪的 Agent").foregroundStyle(Color.muted).font(.system(size: 13))
                    Button(model.onlyLive ? "查看全部会话" : "接入其他 Agent") { if model.onlyLive { model.onlyLive = false } else { model.openIntegrations() } }.buttonStyle(.plain).foregroundStyle(Color.jade)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.visible) { item in
                            SessionRow(book:model.artwork, item:item, privacy:model.hideProjects, showQuota:model.showQuota,
                                       count:model.trustCount(item), trust:{ model.toggleTrust(item) },
                                       open:{ model.openSession(item) }, jump:{ model.jump(item) })
                        }
                    }.padding(.vertical, 6).padding(.horizontal, 19)
                }
            }
            Divider().overlay(Color.line).padding(.horizontal, 20)
            if model.quotas.isEmpty {
                HStack(spacing: 6) {
                    Circle().fill(Color.jade).frame(width: 6, height: 6)
                    Text("\(model.working) 进行中")
                    if model.waiting > 0 { Text("·  \(model.waiting) 待确认").foregroundStyle(Color.amber) }
                    Spacer()
                    Text("最近 24 小时")
                }.font(.system(size: 12)).foregroundStyle(Color.muted).padding(.horizontal, 22).frame(height: 49)
            } else {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Codex").font(.system(size: 12, weight: .semibold))
                        Text("剩余额度").font(.system(size: 10)).foregroundStyle(Color.muted)
                    }
                    ForEach(Array(model.quotas.prefix(2).enumerated()), id: \.offset) { _, quota in
                        Meter(quota: quota)
                    }
                }.padding(.horizontal, 22).frame(height: 64)
            }
        }
    }
}

private struct Meter: View {
    let quota: Quota
    private var color: Color { quota.remainingPercent <= 10 ? .coral : quota.remainingPercent <= 25 ? .amber : .jade }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text(quota.label).foregroundStyle(Color.muted)
                Text(quota.remainingLabel).foregroundStyle(color).bold()
                Spacer(minLength: 0)
                if let reset = quota.resetsAt {
                    Text(reset.formatted(.dateTime.month(.twoDigits).day().hour().minute()) + " 重置")
                        .font(.system(size: 10)).foregroundStyle(Color.muted).minimumScaleFactor(0.75)
                }
            }.lineLimit(1).font(.system(size: 11)).monospacedDigit()
            GeometryReader { box in
                Capsule().fill(Color.line)
                    .overlay(alignment: .leading) { Capsule().fill(color).frame(width: box.size.width * quota.remainingPercent / 100) }
            }.frame(height: 4)
        }.help("套餐窗口剩余比例。悬停在 Codex 会话上可查看上下文剩余 token。采样于 " + quota.sampledAt.formatted())
    }
}

private struct SessionRow: View {
    let book: Artwork
    let item: AgentSession
    let privacy: Bool
    let showQuota: Bool
    let count: Int?
    let trust: () -> Void
    let open: () -> Void
    let jump: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                ProviderLogo(book:book,provider:item.provider,size:33)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(privacy ? item.provider : (item.title ?? item.project)).font(.system(size: 14, weight: .semibold))
                            .truncationMode(.middle)
                        if let count {
                            Label("托管 \(count)",systemImage:"checkmark.shield.fill")
                                .font(.system(size:10,weight:.semibold)).foregroundStyle(Color.jade).layoutPriority(2)
                        }
                        Text("#" + String(item.id.suffix(5))).font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color.muted.opacity(0.8)).layoutPriority(1)
                    }
                    HStack(spacing: 5) {
                        if hover, showQuota, let count = item.contextRemaining {
                            Text("上下文剩余约 \(count.formatted()) tokens").foregroundStyle(Color.jade)
                        } else {
                            if !privacy { Text(item.provider); Text("·") }
                            if item.title != nil && !privacy { Text(item.project).truncationMode(.middle).layoutPriority(-1); Text("·") }
                            if item.origin == "子任务" { Text("子任务 ·") }
                            Text(item.detail)
                        }
                    }.font(.system(size: 11)).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: hover ? (privacy ? "arrow.up.right" : "chevron.right") : item.state.symbol).font(.system(size: 10))
                        Text(item.state == .waiting ? "去处理" : item.state.label).font(.system(size: 12, weight: .medium))
                    }.foregroundStyle(item.state.color)
                    SessionClock(item: item)
                }.layoutPriority(1)
            }.lineLimit(1).padding(.horizontal, 11).frame(height: 56)
                .background((item.state == .waiting ? Color.amber : Color.letters).opacity(hover ? 0.12 : (item.state == .waiting ? 0.08 : 0)), in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
        .help(privacy ? "返回会话或打开项目目录" : ["展开会话",item.title, item.cwd ?? item.provider, item.updatedAt.formatted()].compactMap { $0 }.joined(separator: " · "))
        .contextMenu {
            if showQuota, let count = item.contextRemaining {
                Text("上下文剩余约 \(count.formatted()) tokens")
                Divider()
            }
            if !privacy, SessionGrant.client(item) != nil {
                Button(action:trust) {
                    Label(count == nil ? "开启本次会话托管…" : "停止托管 · 已确认 \(count ?? 0) 次",
                          systemImage:count == nil ? "shield" : "checkmark.shield.fill")
                }
                Divider()
            }
            Button("返回会话或打开目录", action: jump)
            if let cwd = item.cwd, cwd.hasPrefix("/") {
                Button("在访达中显示项目") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)]) }
            }
            Button("复制会话 ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.sessionID, forType: .string)
            }
        }
    }
}

/// Only mounted when the activity list is visible. No timer requests a scan.
struct SessionClock: View {
    let item: AgentSession
    var body: some View {
        Group {
            if item.isLive {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(item.clockText(at: context.date))
                }
            } else if item.startedAt != nil && item.state != .idle {
                Text(item.clockText(at: item.updatedAt))
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(item.clockText(at: context.date))
                }
            }
        }
        .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.muted)
        .help(item.startedAt.map { "本轮开始 " + $0.formatted() } ?? "缺少本轮起点，按已观测时间显示")
    }
}
