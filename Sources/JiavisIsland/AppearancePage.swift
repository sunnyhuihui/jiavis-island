import AppKit
import SwiftUI
import UniformTypeIdentifiers
import IslandCore

struct AppearancePage: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var book: Artwork
    @State private var selected = "jarvis"

    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            ZStack(alignment:.top) {
                LinearGradient(colors:[Color.adaptive(0xCAEDEB,0x204044),Color.adaptive(0xE0DEFC,0x292752)],
                               startPoint:.topLeading,endPoint:.bottomTrailing)
                VStack(spacing:13) {
                    HStack(spacing:0) {
                        Group {
                            if model.showFaces { CrownFaces(model:model,preview:true) }
                            else { Color.clear }
                        }.frame(width:64)
                        Spacer()
                        Circle().fill(Color(white:0.12)).frame(width:8,height:8)
                        Spacer()
                        Image(systemName:"tray.fill").foregroundStyle(.white.opacity(0.8)).frame(width:64)
                    }.padding(.horizontal,24).frame(width:286,height:44).background(.black,in:IslandShape(radius:17))
                    Text("Jarvis 01").font(.system(size:15,weight:.semibold,design:.rounded))
                    Text(!model.showFaces ? (model.crownVisibility == .hidden ? "隐藏头像，仍显示任务数量和暂存区" : "有进行中或待确认的任务时显示头像") :
                         model.mascotStyle == .providers ? "优先显示正在工作的 Agent，空闲时显示 Jarvis" : "工作时眨眼，待确认时轻跳，空闲时闭眼").font(.system(size:12)).foregroundStyle(Color.muted)
                }
            }.frame(height:117).clipShape(RoundedRectangle(cornerRadius:16))
            VStack(alignment:.leading,spacing:13) {
                HStack {
                    Label("外观模式",systemImage:"circle.lefthalf.filled")
                    Spacer()
                    Picker("外观模式",selection:$model.theme) {
                        ForEach(IslandTheme.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:233).controlSize(.regular)
                }
                HStack {
                    Label("显示头像",systemImage:"eye")
                    Spacer()
                    Picker("显示头像",selection:$model.crownVisibility) {
                        ForEach(CrownVisibility.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:254).controlSize(.regular)
                }
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Label("空闲时隐藏灵动岛",systemImage:"rectangle.dashed")
                        Text("开始工作或有提醒时自动出现，随时可从菜单栏打开。")
                            .font(.caption).foregroundStyle(Color.muted)
                    }
                    Spacer()
                    Toggle("空闲时隐藏灵动岛",isOn:$model.hideIdleIsland).labelsHidden()
                }
                HStack {
                    Label("刘海头像",systemImage:"person.2")
                    Spacer()
                    Picker("刘海头像",selection:$model.mascotStyle) {
                        ForEach(MascotStyle.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:233).controlSize(.regular)
                }
                HStack {
                    Label("小伙伴动画",systemImage:"sparkles")
                    Spacer()
                    Toggle("小伙伴动画",isOn:$model.animate).labelsHidden()
                }
                Divider()
                HStack(spacing:10) {
                    Group {
                        if selected == "jarvis" || selected == "buddy" {
                            Mascot(book:book,size:40,buddy:selected == "buddy",active:model.animate)
                        } else { ProviderLogo(book:book,provider:Artwork.labels[selected] ?? "",size:36) }
                    }.frame(width:44)
                    Picker("自定义图标",selection:$selected) {
                        Text("Jarvis").tag("jarvis")
                        Text("小伙伴").tag("buddy")
                        Divider()
                        ForEach(Bridge.providers.keys.sorted(),id:\.self) { key in
                            Text(Bridge.providers[key]!).tag(key)
                        }
                    }.labelsHidden().frame(maxWidth:145).controlSize(.regular)
                    Spacer()
                    Button("选择图片…",action:choose).controlSize(.regular)
                    Button("恢复默认") {
                        do { try book.set(nil,for:selected) } catch { showError(error) }
                    }.disabled(book.personal[selected] == nil)
                }
                Text("图片仅在本机保存为小尺寸副本。支持 PNG、JPEG、HEIC、WebP 和 GIF 首帧，最大 16 MB。低电量或减弱动态效果时停止动画。")
                    .font(.system(size:12)).foregroundStyle(Color.muted).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            }.padding(16).background(Color.surface,in:RoundedRectangle(cornerRadius:16))
                .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(Color.line))
        }
    }

    private func choose() {
        let picker = NSOpenPanel()
        picker.title = "自定义 " + (Artwork.labels[selected] ?? "")
        picker.prompt = "使用图片"
        picker.allowedContentTypes = [.png,.jpeg,.heic,.webP,.gif]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do { try book.set(url,for:selected) }
        catch {
            let alert = NSAlert()
            alert.messageText = "无法使用这张图片"
            alert.informativeText = "请重新选择有效的图片，大小需在 16 MB 以内。"
            alert.runModal()
        }
    }
}
