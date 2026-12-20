import SwiftUI
import IslandCore

struct ResponseCard: View {
    @ObservedObject var model: IslandModel
    let request: AgentRequest
    let count: Int
    let history: () -> Void
    @State private var selected: [String:Set<String>] = [:]
    @State private var custom: [String:String] = [:]
    @State private var reason = ""
    @State private var confirming = false
    @State private var rejecting = false
    @State private var sending = false

    private var permission: Bool { request.questions.isEmpty }
    private var answers: [String:String] {
        var result: [String:String] = [:]
        for question in request.questions {
            let key = question.question
            var values = (question.options ?? []).map(\.label).filter { selected[key]?.contains($0) == true }
            if let text = custom[key]?.trimmingCharacters(in:.whitespacesAndNewlines), !text.isEmpty {
                if question.multiSelect != true { values = [] }
                values.append(text)
            }
            if !values.isEmpty { result[key] = values.joined(separator:", ") }
        }
        return result
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:7) {
                Image(systemName:"hand.raised.fill")
                Text(request.isScript ? "脚本提问" : request.label).fontWeight(.semibold).lineLimit(1)
                if count > 1 { Text("1 / \(count)").font(.caption) }
                Spacer()
                Button("对话过程",action:history).buttonStyle(.plain).foregroundStyle(Color.muted)
                Image(systemName:"chevron.right").font(.system(size:10)).foregroundStyle(Color.muted)
            }.foregroundStyle(Color.amber).font(.system(size:12))
                .padding(.horizontal,12).frame(height:36)
                .background(Color.amber.opacity(0.10),in:RoundedRectangle(cornerRadius:11))
                .padding(.top,12)
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if permission {
                        ToolPreview(request:request)
                    } else {
                        ForEach(request.questions,id:\.question) { question in
                            questionBody(question)
                        }
                    }
                }.padding(.vertical,12).padding(.horizontal,2)
            }
            Divider().overlay(Color.line)
            if rejecting || permission && !confirming {
                TextField("拒绝时附上原因（可选）",text:$reason,axis:.vertical)
                    .lineLimit(1...3).textFieldStyle(.plain).font(.system(size:12))
                    .padding(9).background(Color.wash,in:RoundedRectangle(cornerRadius:9)).padding(.top,10)
            }
            if confirming {
                Text("仅自动允许 Claude Code 在此项目读取这份原文。文件内容发生变化后需要重新确认，可在设置中移除。")
                    .font(.system(size:12)).lineSpacing(3).foregroundStyle(Color.amber).padding(.top,10)
            }
            actions.padding(.top,10).disabled(sending)
            HStack {
                TimelineView(.periodic(from:.now,by:1)) { context in
                    let seconds = max(0,Int(ceil(request.deadline.timeIntervalSince(context.date))))
                    Text("\(seconds) 秒后交回\(request.isScript ? "脚本" : "客户端")").monospacedDigit()
                        .foregroundStyle(seconds < 10 ? Color.amber : Color.muted)
                }
                Spacer()
                Button(request.isScript ? "交回脚本" : "回客户端处理") { send(.handoff) }
                    .foregroundStyle(Color.ocean).buttonStyle(.plain).disabled(sending)
            }.font(.system(size:11)).padding(.vertical,11)
        }.padding(.horizontal,25)
    }

    private func questionBody(_ question: AgentQuestion) -> some View {
        let key = question.question
        let multiple = question.multiSelect == true
        let choices = question.options ?? []
        return VStack(alignment:.leading,spacing:8) {
            if !choices.isEmpty {
                HStack(spacing:7) {
                    if let header = question.header {
                        Text(header).fontWeight(.medium).foregroundStyle(Color.lavender)
                            .padding(.horizontal,8).padding(.vertical,4).background(Color.lavender.opacity(0.11),in:Capsule())
                    }
                    Text(multiple ? "多选" : "单选").foregroundStyle(Color.muted)
                }.font(.system(size:11))
            }
            Text(verbatim:key).font(.system(size:14,weight:.semibold)).lineSpacing(3)
                .fixedSize(horizontal:false,vertical:true).padding(.bottom,2)
            ForEach(choices,id:\.label) { option in
                let picked = selected[key]?.contains(option.label) == true
                Button {
                    if multiple {
                        if picked { selected[key]?.remove(option.label) }
                        else { selected[key,default:[]].insert(option.label) }
                    } else {
                        selected[key] = [option.label]
                        custom[key] = nil
                    }
                } label: {
                    HStack(alignment:.top,spacing:9) {
                        Image(systemName:multiple ? (picked ? "checkmark.square.fill" : "square") :
                                (picked ? "circle.inset.filled" : "circle"))
                            .font(.system(size:15)).foregroundStyle(picked ? Color.ocean : Color.muted)
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:option.label).font(.system(size:13,weight:.medium))
                            if let details = option.description, !details.isEmpty {
                                Text(verbatim:details).foregroundStyle(Color.muted).font(.system(size:11)).lineSpacing(2)
                            }
                        }.fixedSize(horizontal:false,vertical:true)
                        Spacer(minLength:0)
                    }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
                        .background(picked ? Color.ocean.opacity(0.10) : Color.surface,in:RoundedRectangle(cornerRadius:10))
                        .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(picked ? Color.ocean : Color.line))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(picked ? "已选" : "未选")
            }
            TextField(choices.isEmpty ? "输入你的回答" : "其他回答…",text:Binding(get:{ custom[key] ?? "" },set:{ value in
                if !multiple && !value.isEmpty { selected[key] = nil }
                custom[key] = value
            }),axis:.vertical).lineLimit(1...5).textFieldStyle(.plain).font(.system(size:13))
                .padding(10).background(Color.wash,in:RoundedRectangle(cornerRadius:10))
        }
    }

    private var actions: some View {
        HStack(spacing:9) {
            if confirming {
                action("取消",.muted) { confirming = false }
                action("确认并记住此文档",.jade,primary:true) { send(.remember) }
            } else if rejecting {
                action("取消",.muted) { rejecting = false }
                action("确认拒绝",.coral,primary:true) { send(.deny) }
            } else if permission {
                action("拒绝",.coral) { send(.deny) }
                if request.document != nil && model.canSaveRule() {
                    action("以后允许…",.ocean) { confirming = true }
                }
                action("允许一次",.jade,primary:true) { send(.once) }
            } else {
                action("拒绝…",.coral) { rejecting = true }
                let valid = request.accepts(AgentDecision(request.id,.answer,answers:answers))
                action("发送回答",valid ? .ocean : .muted,primary:valid) { send(.answer) }.disabled(!valid)
            }
        }
    }

    private func action(_ title: String, _ color: Color, primary: Bool = false,
                        tapped: @escaping () -> Void) -> some View {
        Button(action:tapped) {
            Text(title).font(.system(size:13,weight:.semibold)).frame(maxWidth:.infinity).frame(height:35)
                .foregroundStyle(primary ? Color.ink : color)
                .background(primary ? color : color.opacity(0.12),in:RoundedRectangle(cornerRadius:10))
        }.buttonStyle(.plain)
    }

    private func send(_ action: AgentDecision.Action) {
        guard !sending else { return }
        let reply = AgentDecision(request.id,action,reason:action == .deny ? reason : "",
                                  answers:action == .answer ? answers : [:])
        guard request.accepts(reply) else { model.report("请求已过期，或回答超出长度限制"); return }
        sending = true
        model.respond(request,reply)
    }
}
