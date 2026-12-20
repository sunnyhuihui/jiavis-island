import SwiftUI
import IslandCore

struct SessionDetail: View {
    @ObservedObject var model: IslandModel
    let item: AgentSession
    @State private var follow = true
    @State private var seeHistory = false
    private var messages: [SessionStep] { model.transcript + (model.ephemeral[item.id] ?? []) }
    private var requests: [AgentRequest] { model.pending.filter { $0.session.id == item.id } }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:9) {
                IconButton("chevron.left","返回会话列表") { model.closeDetail() }
                ProviderLogo(book:model.artwork,provider:item.provider,size:32)
                VStack(alignment:.leading,spacing:3) {
                    Text(item.title ?? item.project).font(.system(size:14,weight:.semibold)).truncationMode(.middle)
                    HStack(spacing:5) {
                        Text(item.provider)
                        if item.title != nil { Text("·"); Text(item.project).truncationMode(.middle) }
                        Text("·")
                        Text(item.state.label).foregroundStyle(item.state.color)
                    }.font(.system(size:11)).foregroundStyle(Color.muted)
                }
                Spacer(minLength:2)
                SessionClock(item:item)
                IconButton("arrow.up.right.square","返回会话或打开项目目录") { model.jump(item) }
            }.lineLimit(1).frame(height:61).padding(.horizontal,21)
            Divider().overlay(Color.line).padding(.horizontal,23)
            if let request = requests.first, !seeHistory {
                ResponseCard(model:model,request:request,count:requests.count) { seeHistory = true }.id(request.id)
            } else {
                if let request = requests.first {
                    Button { seeHistory = false } label: {
                        HStack {
                            Image(systemName:"hand.raised.fill")
                            Text(request.label)
                            Spacer()
                            Text("去处理")
                            Image(systemName:"chevron.right")
                        }.font(.system(size:12,weight:.medium)).lineLimit(1).padding(10)
                            .foregroundStyle(Color.amber).background(Color.amber.opacity(0.12),in:RoundedRectangle(cornerRadius:10))
                    }.buttonStyle(.plain).padding(.horizontal,24).padding(.top,10)
                } else if item.state == .waiting {
                    HStack(spacing:9) {
                        Image(systemName:"hand.raised.fill").foregroundStyle(Color.amber)
                        Text("当前没有可回传的请求，请在原客户端处理。").foregroundStyle(Color.muted)
                        Spacer()
                        Button(["Codex","WorkBuddy"].contains(item.provider) ? "前往" : "打开项目") { model.jump(item) }.foregroundStyle(Color.ocean).buttonStyle(.plain)
                    }.font(.system(size:12)).padding(.horizontal,26).padding(.top,12)
                }
                timeline
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .onChange(of:requests.first?.id) { _ in seeHistory = false }
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:13) {
                    if model.reading {
                        ProgressView().controlSize(.small).frame(maxWidth:.infinity)
                    } else if model.transcript.count >= model.detailLimit && model.detailLimit < 160 {
                        Button("加载更早消息") {
                            follow = false
                            model.loadDetail(limit:160)
                        }.buttonStyle(.plain).foregroundStyle(Color.ocean).frame(maxWidth:.infinity)
                    }
                    if messages.isEmpty && !model.reading {
                        VStack(spacing:10) {
                            Image(systemName:"text.bubble").font(.system(size:26)).foregroundStyle(Color.muted)
                            Text(item.detail).fontWeight(.medium)
                            Text("这条会话暂时只有状态。\n有公开消息或工具步骤后会在这里显示。")
                                .font(.system(size:12)).lineSpacing(3).foregroundStyle(Color.muted)
                                .multilineTextAlignment(.center)
                        }.frame(maxWidth:.infinity).padding(.top,70)
                    }
                    ForEach(Array(messages.enumerated()),id:\.offset) { _,entry in
                        MessageLine(entry:entry,name:item.provider)
                    }
                    Color.clear.frame(height:1).id("tail")
                }.padding(.horizontal,26).padding(.top,14).padding(.bottom,6)
            }
            .onAppear { if follow { proxy.scrollTo("tail",anchor:.bottom) } }
            .onChange(of:messages.last) { _ in if follow { proxy.scrollTo("tail",anchor:.bottom) } }
            Divider().overlay(Color.line).padding(.horizontal,22)
            HStack(spacing:6) {
                Image(systemName:"lock")
                Text("仅在本机显示 · 最近 \(messages.count) 条")
                Spacer()
                Button {
                    follow.toggle()
                    if follow { proxy.scrollTo("tail",anchor:.bottom) }
                } label: {
                    Label(follow ? "跟随最新" : "已暂停跟随",systemImage:follow ? "arrow.down.circle.fill" : "pause.circle")
                        .foregroundStyle(follow ? Color.jade : Color.muted)
                }.buttonStyle(.plain)
            }.padding(.horizontal,27).frame(height:42).font(.system(size:11)).foregroundStyle(Color.muted)
        }
    }
}

private struct MessageLine: View {
    let entry: SessionStep
    let name: String

    private var style: (String,String,Color) {
        switch entry.kind {
        case .user: return ("person.fill","你",.lavender)
        case .assistant: return ("sparkle",name,.jade)
        case .tool: return ("terminal","工具调用",.ocean)
        case .result: return ("arrow.turn.down.right","工具结果",.muted)
        case .question: return ("hand.raised","提问",.amber)
        }
    }

    var body: some View {
        let compact = entry.kind == .tool || entry.kind == .result
        let (icon,label,color) = style
        HStack(alignment:.top,spacing:10) {
            Image(systemName:icon).font(.system(size:11,weight:.semibold)).foregroundStyle(color)
                .frame(width:24,height:24).background(color.opacity(0.11),in:Circle())
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text(label).foregroundStyle(color).font(.system(size:12,weight:.semibold))
                    Spacer()
                    if let date = entry.date {
                        Text(date.formatted(.dateTime.hour().minute().second())).monospacedDigit()
                            .font(.system(size:10)).foregroundStyle(Color.muted)
                    }
                }.padding(.top,3)
                Text(verbatim:entry.text).textSelection(.enabled).lineSpacing(3)
                    .font(.system(size:compact ? 12 : 13,design:compact ? .monospaced : .default))
                    .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                    .padding(compact ? 9 : 0)
                    .background(compact ? Color.wash : .clear,in:RoundedRectangle(cornerRadius:9))
            }
        }
    }
}
