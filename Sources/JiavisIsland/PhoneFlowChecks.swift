#if DEBUG
import AppKit
import IslandCore

extension SelfCheck {
    static func phoneDocuments(_ temp: URL) throws {
        let root = temp.appendingPathComponent("phone-home").standardizedFileURL
        let project = root.appendingPathComponent("Demo")
        try LocalData.ensure(project)
        let note = project.appendingPathComponent("file.md")
        try Data("Public\napi_key=hide_this_secret".utf8).write(to:note)
        let picture = project.appendingPathComponent("image.png")
        try FileManager.default.copyItem(at:Artwork.resources.appendingPathComponent("AgentIcons/codex.png"),to:picture)
        let pdf = project.appendingPathComponent("pages.pdf")
        var media = CGRect(x:0,y:0,width:400,height:640)
        let ctx = CGContext(pdf as CFURL,mediaBox:&media,nil)!
        for _ in 1...2 { ctx.beginPDFPage(nil); ctx.fill(media.insetBy(dx:45,dy:35)); ctx.endPDFPage() }
        ctx.closePDF()
        let content = [SessionStep(.assistant,"![图](image.png)\n[文档](file.md) · [PDF](pages.pdf)"),
                       SessionStep(.tool,"never-shared")]
        let id = UUID()
        let doc = PhoneDocument(conversation:id,rows:content,cwd:project.path,files:true,live:true,page:0,prior:[:],home:root)
        let json = String(decoding:try JSONEncoder().encode(doc.detail),as:UTF8.self)
        precondition(!json.contains("never-shared") && !json.contains(root.path) && doc.references.count == 3)
        for asset in doc.detail.lines.first!.assets! {
            let source = doc.references[asset.id]!
            let preview = PhoneDocument.preview(asset.id,source:source,page:0)!
            if asset.kind == .text {
                precondition(preview.text?.contains("Public") == true && preview.text?.contains("hide_this_secret") == false)
            } else {
                precondition(NSImage(data:preview.image!) != nil && preview.image!.count <= 28500)
            }
            precondition((PhoneDocument.preview(asset.id,source:source,page:1) != nil) == (asset.kind == .document))
            precondition(PhoneDocument.preview(asset.id,source:source,page:-1) == nil)
        }
        let denied = PhoneDocument(conversation:id,rows:content,cwd:project.path,files:false,live:false,page:0,prior:[:],home:root)
        precondition(denied.references.isEmpty)
        for target in [".env","credentials.json","a/../.ssh/key.txt","../../outside.png","private/item.csv"] {
            precondition(PhoneDocument.local(project.appendingPathComponent(target),cwd:project.path,home:root) == nil)
        }
        let link = project.appendingPathComponent("symlink.png")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:picture)
        precondition(PhoneDocument.preview(id,source:.file(link,project),page:0) == nil)
        try FileManager.default.removeItem(at:picture)
        precondition(PhoneDocument.preview(id,source:.file(picture,project),page:0) == nil)
        try Data((String(repeating:" ",count:4610)+"password=should_not_split_between_pages\n" + String(repeating:"正文",count:80)).utf8).write(to:note)
        let joined = [0,1].compactMap { PhoneDocument.preview(id,source:.file(note,project),page:$0)?.text }.joined()
        precondition(!joined.contains("split_between_pages") && joined.hasPrefix("    ") && joined.hasSuffix("正文"))
        let huge = [SessionStep(.assistant,String(repeating:"数据",count:14000)+"末尾")]
        let bounded = PhoneDocument(conversation:id,rows:huge,cwd:nil,files:false,live:true,page:0,prior:[:])
        precondition(bounded.detail.lines.last?.text.hasSuffix("末尾") == true && bounded.references.count == 1)
        let older = (1...50).map { SessionStep(.user,"row \($0)") }
        let previous = PhoneDocument(conversation:id,rows:older,cwd:nil,files:false,live:false,page:1,prior:[:])
        precondition(previous.detail.page == 1 && previous.detail.lines.first?.text == "row 3" && previous.detail.lines.last?.text == "row 26")
        print("✓ Phone · bounded images, PDF pages, text redaction, paging, missing files and symlinks")
    }

    static func simulatedBuddy(_ root: URL) -> AgentInstallation {
        // Deterministic offline subprocess. Never use the operator's signed-in clients.
        let program = #"""
        import sys,json,uuid,time
        text=sys.stdin.read().strip()
        assert text and text not in sys.argv
        session=sys.argv[sys.argv.index('--resume')+1] if '--resume' in sys.argv else str(uuid.uuid4())
        def emit(**data):print(json.dumps(dict(data,session_id=session)),flush=True)
        emit(type="system",subtype="init")
        emit(type="stream_event",event={"type":"content_block_delta","delta":{"type":"text_delta","text":"第一段"}})
        time.sleep(5.5)
        emit(type="assistant",message={"role":"assistant","content":[{"type":"text","text":"第一段 · 第二段"}]})
        emit(type="result",subtype="success",result="第一段 · 第二段")
        """#
        return AgentInstallation(executable:URL(fileURLWithPath:"/usr/bin/python3"),prefix:["-I","-u","-c",program],
                                 environment:["HOME":root.path,"PATH":"/usr/bin:/bin","PYTHONUTF8":"1"])
    }
}
#endif
