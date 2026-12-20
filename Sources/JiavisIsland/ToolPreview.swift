import SwiftUI
import IslandCore

/// Show the entire request. Only use a tailored layout when every field is accounted for.
struct ToolPreview: View {
    let request: AgentRequest

    private enum Content {
        case change(file: String, before: String, after: String, all: Bool)
        case command(String, String?)
        case raw
    }

    private var content: Content {
        guard let params = try? JSONSerialization.jsonObject(with:Data(request.input.utf8)) as? [String:Any]
        else { return .raw }
        let fields = Set(params.keys)
        if request.tool == "Edit", fields.isSubset(of:["file_path","old_string","new_string","replace_all"]),
           let file = params["file_path"] as? String, let before = params["old_string"] as? String,
           let after = params["new_string"] as? String,
           params["replace_all"] == nil || params["replace_all"] is Bool {
            return .change(file:file,before:before,after:after,all:params["replace_all"] as? Bool == true)
        }
        if request.tool == "Bash", fields.isSubset(of:["command","description"]),
           let command = params["command"] as? String, params["description"] == nil || params["description"] is String {
            return .command(command,params["description"] as? String)
        }
        return .raw
    }

    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            if let path = request.session.cwd {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Image(systemName:"folder")
                    Text(verbatim:path).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }.font(.system(size:11,design:.monospaced)).foregroundStyle(Color.muted)
            }
            switch content {
            case .change(let file,let before,let after,let all):
                Text(verbatim:file).font(.system(size:13,weight:.medium,design:.monospaced)).textSelection(.enabled)
                Text(all ? "替换全部匹配" : "替换一处").font(.system(size:11)).foregroundStyle(Color.muted)
                VStack(spacing:1) {
                    code(before,prefix:"−",color:.coral)
                    code(after,prefix:"+",color:.jade)
                }.clipShape(RoundedRectangle(cornerRadius:10))
                raw
            case .command(let command,let description):
                if let description { Text(verbatim:description).font(.system(size:13)).textSelection(.enabled) }
                code(command,prefix:"$",color:.ocean).clipShape(RoundedRectangle(cornerRadius:10))
                raw
            case .raw:
                code(request.input,prefix:"",color:.letters).clipShape(RoundedRectangle(cornerRadius:10))
            }
        }
    }

    private var raw: some View {
        DisclosureGroup("查看原始参数") {
            code(request.input,prefix:"",color:.letters).clipShape(RoundedRectangle(cornerRadius:9))
        }.font(.system(size:11)).foregroundStyle(Color.muted)
    }

    private func code(_ text: String, prefix: String, color: Color) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:9) {
            if !prefix.isEmpty { Text(prefix).fontWeight(.semibold) }
            Text(verbatim:text.isEmpty ? "（空）" : text).lineSpacing(3)
                .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.leading)
        }.font(.system(size:12,design:.monospaced)).foregroundStyle(color)
            .padding(11).background(color.opacity(0.09))
    }
}
