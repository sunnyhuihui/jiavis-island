import AppKit
import SwiftUI
import IslandCore

struct IslandShape: Shape {
    var radius: CGFloat
    func path(in r: CGRect) -> Path {
        let bottom = min(radius, r.height * 0.65)
        var p = Path()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: r.width, y: 0))
        p.addLine(to: CGPoint(x: r.width, y: r.height - bottom))
        p.addQuadCurve(to: CGPoint(x: r.width - bottom, y: r.height), control: CGPoint(x: r.width, y: r.height))
        p.addLine(to: CGPoint(x: bottom, y: r.height))
        p.addQuadCurve(to: CGPoint(x: 0, y: r.height - bottom), control: CGPoint(x: 0, y: r.height))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    @State private var dropping = false
    private var shape: IslandShape { IslandShape(radius: model.expanded ? 26 : 15) }

    var body: some View {
        VStack(spacing: 0) {
            crown.frame(height: model.top)
            if model.expanded {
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
                                .foregroundStyle(model.tab == tab ? Color.white : Color.muted)
                                .background(model.tab == tab ? .white.opacity(0.105) : .clear, in: Capsule())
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
                    IconButton("keyboard", "快速启动") { model.openLauncher() }
                }.padding(.horizontal, 17).frame(height: 48)
                Divider().overlay(Color.line).padding(.horizontal, 20)
                if model.tab == .activity { ActivityList(model: model) }
                else { ShelfList(model: model) }
            } else if let shortcut = model.introduction {
                Button { model.openLauncher() } label: {
                    HStack(spacing: 10) {
                        KeyHint(shortcut)
                        Text("打开启动器").fontWeight(.medium)
                        Spacer()
                        Image(systemName: "tray.and.arrow.down").foregroundStyle(Color.lavender)
                        Text("拖文件到刘海暂存").foregroundStyle(Color.muted)
                    }.font(.system(size: 13)).padding(.horizontal, 23)
                        .frame(height: 58).contentShape(Rectangle())
                }.buttonStyle(.plain)
            } else if let item = model.toast {
                Button { model.jump(item) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.state.symbol).font(.system(size: 18)).foregroundStyle(item.state.color)
                        Text(item.provider).fontWeight(.semibold)
                        if !model.hideProjects { Text(item.project).foregroundStyle(Color.muted).truncationMode(.middle) }
                        Spacer()
                        Text(item.state.label).foregroundStyle(item.state.color)
                        Image(systemName: "arrow.up.right").foregroundStyle(Color.muted)
                    }.font(.system(size: 13)).lineLimit(1).padding(.horizontal, 22)
                        .frame(height: 58).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .frame(width: model.width, height: model.height, alignment: .top)
        .background(LinearGradient(colors: [.black, model.expanded ? Color(white: 0.058) : .black],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(shape)
        .overlay(shape.stroke(dropping ? Color.jade : .white.opacity(model.expanded ? 0.15 : 0.06),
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
        .environment(\.colorScheme, .dark).foregroundStyle(.white).tint(.jade)
    }

    private var crown: some View {
        HStack(spacing: 0) {
            Button {
                if model.expanded && model.locked && model.tab == .activity { model.close() }
                else { model.show(.activity, true) }
            } label: {
                HStack(spacing: 5) {
                    if model.expanded {
                        Mark(size: 18)
                        Text("jiavis-island").font(.system(size: 12, weight: .semibold, design: .rounded))
                    } else if model.waiting > 0 {
                        Image(systemName: "hand.raised.fill").foregroundStyle(Color.amber)
                        Text("\(model.waiting)").foregroundStyle(Color.amber)
                    } else if model.working > 0 {
                        Signal().frame(width: 17, height: 16)
                        Text("\(model.working)").foregroundStyle(Color.jade)
                    } else { Mark(size: 19) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain).help("会话 · \(model.working) 进行中，\(model.waiting) 待确认")
            Color.clear.frame(width: model.cutout).contentShape(Rectangle()).onTapGesture {
                if model.expanded && model.locked { model.close() } else { model.show(model.tab, true) }
            }
            if model.expanded {
                HStack(spacing: 3) {
                    IconButton(model.locked ? "pin.fill" : "pin", model.locked ? "取消固定" : "固定面板",
                               selected: model.locked) { model.locked.toggle() }
                    IconButton("gearshape", "设置") { model.openSettings() }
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
        }.font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
    }
}

/// The render server animates the meters without recalculating SwiftUI layout on every display frame.
private struct Signal: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 17, height: 16))
        view.wantsLayer = true
        for i in 0..<4 {
            let bar = CALayer()
            bar.backgroundColor = NSColor(srgbRed: 0.39, green: 0.93, blue: 0.79, alpha: 1).cgColor
            bar.bounds = CGRect(x: 0, y: 0, width: 2.5, height: [8,14,12,9][i])
            bar.position = CGPoint(x: 1.5 + 4.5 * CGFloat(i), y: 8)
            bar.cornerRadius = 1.25
            view.layer?.addSublayer(bar)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        for (i, bar) in (view.layer?.sublayers ?? []).enumerated() {
            if still || ProcessInfo.processInfo.isLowPowerModeEnabled {
                bar.removeAnimation(forKey: "pulse")
            } else if bar.animation(forKey: "pulse") == nil {
                let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                pulse.fromValue = 0.46
                pulse.toValue = 1
                pulse.duration = 0.49 + Double(i) * 0.06
                pulse.beginTime = CACurrentMediaTime() + 0.14 * Double(i)
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(pulse, forKey: "pulse")
            }
        }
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
                            SessionRow(item: item, privacy: model.hideProjects, showQuota: model.showQuota) { model.jump(item) }
                        }
                    }.padding(.vertical, 6).padding(.horizontal, 10)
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
                Capsule().fill(.white.opacity(0.12))
                    .overlay(alignment: .leading) { Capsule().fill(color).frame(width: box.size.width * quota.remainingPercent / 100) }
            }.frame(height: 4)
        }.help("套餐窗口剩余比例。悬停在 Codex 会话上可查看上下文剩余 token。采样于 " + quota.sampledAt.formatted())
    }
}

private struct SessionRow: View {
    let item: AgentSession
    let privacy: Bool
    let showQuota: Bool
    let jump: () -> Void
    @State private var hover = false
    private var badge: (String, Color) {
        switch item.provider {
        case "Codex": return ("chevron.left.forwardslash.chevron.right", .jade)
        case "Claude Code": return ("sun.max.fill", Color(red: 1, green: 0.61, blue: 0.39))
        case "WorkBuddy": return ("bolt.horizontal.circle.fill", .lavender)
        case "Gemini CLI": return ("sparkle", .lavender)
        case "Cursor": return ("cursorarrow", .white)
        default: return ("terminal", .muted)
        }
    }
    var body: some View {
        Button(action: jump) {
            HStack(spacing: 12) {
                Image(systemName: badge.0).font(.system(size: 16, weight: .semibold)).foregroundStyle(badge.1)
                    .frame(width: 35, height: 35).background(badge.1.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(privacy ? item.provider : (item.title ?? item.project)).font(.system(size: 14, weight: .semibold))
                            .truncationMode(.middle)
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
                        Image(systemName: hover ? "arrow.up.right" : item.state.symbol).font(.system(size: 10))
                        Text(item.state.label).font(.system(size: 12, weight: .medium))
                    }.foregroundStyle(item.state.color)
                    SessionClock(item: item)
                }.layoutPriority(1)
            }.lineLimit(1).padding(.horizontal, 11).frame(height: 56)
                .background(Color.white.opacity(hover ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
        .help(privacy ? "返回会话或打开项目目录" : [item.title, item.cwd ?? item.provider, item.updatedAt.formatted()].compactMap { $0 }.joined(separator: " · "))
        .contextMenu {
            if showQuota, let count = item.contextRemaining {
                Text("上下文剩余约 \(count.formatted()) tokens")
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
private struct SessionClock: View {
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
