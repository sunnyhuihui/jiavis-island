import Foundation
import IslandCore

func mobileChecks() throws {
    let now = Date()
    let auth = String(repeating:"A",count:43)
    let endpoint = URL(string:"https://relay.invalid/apps/jarvis-island")!
    let profile = RelayProfile(endpoint:endpoint,credential:auth,anchor:nil)
    let key = RelayBox.makeKey()
    let box = try RelayBox(key)
    let invite = try PhoneInvite(profile,key:key,expires:now+120).encoded()
    let read = try PhoneInvite.parse(invite,now:now)
    check(read.key == key && read.relay.endpoint == endpoint,"pairing payload round trip")
    rejects("expired invite") { _ = try PhoneInvite.parse(invite,now:now+120) }
    rejects("far future invite") { _ = try PhoneInvite.parse(invite,now:now-60) }
    rejects("malformed pairing code") { _ = try PhoneInvite.parse("JI1.not-base64") }
    rejects("short key") { _ = try RelayBox(Data([1])) }
    check(!profile.replacing(auth + "\n").valid,"header injection blocked")
    check(!RelayProfile(endpoint:endpoint,credential:auth,anchor:Data([42])).valid,"invalid trust material")
    for url in ["http://relay.invalid/apps/jarvis-island","https://a@relay.invalid/apps/jarvis-island",
                "https://relay.invalid/apps/jarvis-island?a=1","https://relay.invalid/apps/jarvis-island#x",
                "https://relay.invalid/another-project"] {
        check(!RelayProfile(endpoint:URL(string:url)!,credential:auth,anchor:nil).valid,"invalid relay route")
    }

    var snapshot = MobileFrame()
    snapshot.sampled = now
    snapshot.quota = ["7 天 · 25%"]
    snapshot.tasks.append(MobileTask(UUID(),agent:"Codex",title:"测试",project:"项目",state:"working",since:now,controllable:true))
    let first = try box.frame(snapshot)
    let second = try box.frame(snapshot)
    check(first != second && !first.contains("Codex"),"new nonce and no cleartext session")
    try check(box.frame(first) == snapshot,"sealed frame round trip")
    check(snapshot.fresh(now+49) && !snapshot.fresh(now+51) && !snapshot.fresh(now-6),"stale or future frames disabled")
    let other = try RelayBox(RelayBox.makeKey())
    rejects("different link") { _ = try other.frame(first) }
    var changed = Data(base64Encoded:first)!
    changed[changed.index(before:changed.endIndex)] ^= 1
    rejects("edited frame") { _ = try box.frame(changed.base64EncodedString()) }
    snapshot.quota = [String(repeating:"a",count:95000)]
    rejects("huge upload") { _ = try box.frame(snapshot) }

    let id = UUID()
    for kind: MobileAction.Kind in [.approve,.deny,.interrupt,.launch,.transcript] {
        check(!MobileAction(kind).valid() && !MobileAction(kind,target:id,text:"x").valid(),"target required without free-form input")
        let action = MobileAction(kind,target:id)
        let envelope = try box.action(action)
        let received = try box.action(envelope)
        check(received.id == action.id && received.target == id && received.kind == kind,"action round trip")
        rejects("swapped action ID") { _ = try box.action(RelayEnvelope(UUID(),box:envelope.box)) }
        rejects("request is not a receipt") { _ = try box.receipt(envelope) }
        rejects("action cannot become a snapshot") { _ = try box.frame(envelope.box) }
        let reply = try box.receipt(MobileReceipt(action.id,true,"OK"))
        try check(box.receipt(reply).id == action.id,"receipt correlation")
        rejects("receipt cannot become an action") { _ = try box.action(reply) }
    }
    let action = MobileAction(.steer,target:id,text:"只检查界面",now:now)
    check(action.valid(now) && !action.valid(now+60) && !action.valid(now-6),"command timing")
    for input in ["  ", "\u{0}", String(repeating:"测",count:700)] {
        check(!MobileAction(.steer,target:id,text:input).valid(),"invalid instruction")
    }
    check(MobileAction(.ping).valid() && !MobileAction(.ping,target:id).valid(),"ping has no target")
    let session = UUID()
    var media = MobileLine("一段消息",fromUser:false)
    media.assets = [MobileAsset(id,"说明.pdf",.document)]
    var screen = MobileFrame()
    screen.detail = MobileDetail(session,lines:[media],hasEarlier:false,live:true,files:true)
    screen.preview = MobilePreview(id,page:0,count:2,image:Data([1,2]))
    screen.agents = TaskAgent.allCases
    screen.workspaces = [MobileWorkspace(UUID(),"Demo")]
    try check(box.frame(box.frame(screen)) == screen,"authenticated stream, preview and task catalog")
    for invalid in [MobileAction(.preview,target:id,page:-1),MobileAction(.observe,target:id,page:12),
                    MobileAction(.start,target:id,text:"new"),MobileAction(.start,target:id,text:" ",agent:.codex),
                    MobileAction(.resume,target:id,text:"continue",agent:.workbuddy),
                    MobileAction(.start,target:id,text:String(repeating:"字",count:2100),agent:.antigravity),
                    MobileAction(.start,target:id,text:String(repeating:"\u{1}",count:1700),agent:.workbuddy),
                    MobileAction(.leave,target:id,text:"x"),MobileAction(.preview,target:id,text:"/etc/hosts"),
                    MobileAction(.interrupt,target:id,page:1)] {
        rejects("invalid scoped request") { _ = try box.action(invalid) }
    }
    for valid in [MobileAction(.observe,target:session),MobileAction(.preview,target:id,page:12),MobileAction(.leave,target:id),
                  MobileAction(.start,target:id,text:"create",agent:.codex),MobileAction(.resume,target:id,text:"continue")] {
        try check(box.action(box.action(valid)).id == valid.id,"new request round trip")
    }
    let reference = session.uuidString
    var codex = AgentWire(.codex)
    codex.bind(reference)
    check(codex.read(["method":"turn/started","params":["threadId":reference,"turn":["id":"one"]]]).first == .turn("one"),"capture turn")
    let part: [String:Any] = ["threadId":reference,"turnId":"one","itemId":"reply","delta":"公开"]
    check(codex.read(["method":"item/agentMessage/delta","params":part]) == [.delta("reply","公开")],"Codex delta")
    check(codex.read(["method":"item/reasoning/textDelta","params":part]).isEmpty,"skip reasoning")
    check(codex.read(["method":"item/agentMessage/delta","params":part.merging(["turnId":"old"]){ _,n in n }]).isEmpty,"skip stale turn")
    check(codex.read(["method":"turn/completed","params":["threadId":reference,"turn":["id":"one","status":"completed"]]]) == [.completed],"turn end")
    var ag = AgentWire(.antigravity)
    check(ag.read(["event":"init","conversation_id":reference]) == [.session(reference)],"bind agy")
    check(ag.read(["event":"step_update","step_update":["step_type":"tool","text_delta":"hidden"]]).isEmpty,"no tool leakage")
    check(ag.read(["event":"step_update","step_update":["step_type":"agent_response","text_delta":"公开"]]) == [.delta("step-0","公开")],"agy delta")
    check(ag.read(["event":"result","result":["status":"SUCCESS","response":"公开"]]) == [.completed],"no agy duplicate")
    var wb = AgentWire(.workbuddy)
    check(wb.read(["type":"system","session_id":reference]) == [.session(reference)],"bind WorkBuddy")
    let event: [String:Any] = ["type":"content_block_delta","delta":["type":"text_delta","text":"帮"]]
    check(wb.read(["type":"stream_event","event":event]) == [.delta("part-0","帮")],"WorkBuddy delta")
    check(wb.read(["type":"stream_event","parent_tool_use_id":"sub","event":event]).isEmpty,"skip WorkBuddy nested tool output")
    let message: [String:Any] = ["role":"assistant","content":[["type":"thinking","text":"private"],["type":"text","text":"帮助"]]]
    check(wb.read(["type":"assistant","message":message]) == [.message("part-0","帮助")],"WorkBuddy public final replaces delta")
    check(wb.read(["type":"result","result":"帮助"]) == [.completed],"no WorkBuddy duplicate")
    print("✓ Encrypted stream, media, versioned controls, agent selection and incremental event parsing")
}
