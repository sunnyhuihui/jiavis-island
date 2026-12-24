import SwiftUI
import IslandCore

struct FinderPage: View {
    @ObservedObject var feature: FinderFeature
    @State private var edit: FinderTemplate?

    private func flag(_ key: WritableKeyPath<FinderOptions,Bool>) -> Binding<Bool> {
        Binding(get:{ feature.options[keyPath:key] },set:{ value in feature.change { $0[keyPath:key] = value } })
    }
    static let labSize = CGSize(width:536,height:596)

    var body: some View {
        Group {
            if FinderFeature.isLab {
                VStack(spacing:0) {
                    master.padding(.horizontal,22).padding(.top,18).padding(.bottom,14)
                    Divider()
                    ScrollView { content.padding(.horizontal,20).padding(.vertical,16) }
                    Divider()
                    HStack(spacing:6) {
                        Image(systemName:"folder.badge.gearshape")
                        Text("关闭窗口后，可从菜单栏「访达增强」再次打开。")
                        Spacer()
                        Button("退出试用") { NSApp.terminate(nil) }.buttonStyle(.borderless)
                    }.foregroundStyle(.secondary).font(.callout).padding(.horizontal,22).frame(height:40)
                }
                .frame(width:Self.labSize.width,height:Self.labSize.height)
                .font(.system(size:13))
                .background(Color(nsColor:.windowBackgroundColor))
            } else { content }
        }
        .toggleStyle(.switch)
        .tint(FinderFeature.isLab ? Color.accentColor : Color.jade)
        .sheet(item:$edit) { item in
            TemplateEditor(item:item) { changed in
                feature.change { value in
                    if let index = value.templates.firstIndex(where:{ $0.id == changed.id }) { value.templates[index] = changed }
                    else { value.templates.append(changed) }
                }
            }
        }
        .onAppear { feature.refresh(inspectingSettings:true) }
    }

    private var master: some View {
        HStack(spacing:12) {
            Image(nsImage:FinderBar.folderIcon).resizable().frame(width:42,height:42)
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                Text(FinderFeature.isLab ? "访达增强" : "启用访达+").font(.system(size:FinderFeature.isLab ? 20 : 14,weight:.semibold))
                Text(feature.options.enabled ? "已开启 · 已选 \([feature.options.address,feature.options.newFile].filter { $0 }.count) 项" : "已关闭，保留分项选择")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text("总开关").fontWeight(.medium)
            Toggle("访达增强",isOn:flag(\.enabled)).labelsHidden().controlSize(.regular)
                .accessibilityIdentifier("finderMaster").accessibilityLabel("访达增强总开关")
        }.disabled(!feature.canSave)
    }

    private func option(_ name: String, _ icon: String, _ detail: String,
                        _ key: WritableKeyPath<FinderOptions,Bool>, _ id: String) -> some View {
        HStack(spacing:12) {
            Image(systemName:icon).foregroundStyle(FinderFeature.isLab ? Color.accentColor : Color.ocean).font(.system(size:17))
                .frame(width:24).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                Text(name).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(name,isOn:flag(key)).labelsHidden().controlSize(.regular)
                .accessibilityLabel(name).accessibilityIdentifier(id)
        }.disabled(!feature.options.enabled || !feature.canSave)
    }

    private var content: some View {
        let opts = feature.options
        return VStack(alignment:.leading,spacing:14) {
            section {
                if !FinderFeature.isLab { master; Divider() }
                option("顶部地址栏","rectangle.topthird.inset.filled","点上级目录跳转，右键复制路径，点当前目录或空白处编辑。",
                       \.address,"finderAddress")
                Divider()
                option(FinderFeature.hasExtension ? "右键新建文件" : "地址栏新建文件","doc.badge.plus",
                       FinderFeature.isLab ? "在个人主目录内的本地文件夹空白处右键新建。" :
                       (FinderFeature.hasExtension ? "点地址栏新建图标，启用扩展后也可右键文件夹空白处。" : "点地址栏新建图标，或右键地址栏空白处。"),
                       \.newFile,"finderNew")
                if !FinderFeature.isLab && opts.showsAddress && !feature.accessibility {
                    Label("请先允许下方的辅助功能，再切换到访达窗口。",systemImage:"info.circle")
                        .foregroundStyle(Color.muted).font(.callout)
                }
            }
            section {
                HStack {
                    Text("系统权限").fontWeight(.semibold)
                    Spacer()
                    #if DEBUG
                    if FinderFeature.isLab {
                        Button("打开测试目录") { (NSApp.delegate as? FinderLab)?.openFolder() }
                            .disabled(!opts.enabled).help("在系统访达打开独立测试目录")
                        Button("免授权试用") { (NSApp.delegate as? FinderLab)?.showExample() }
                            .disabled(!opts.enabled).help("仅在示例窗口内体验地址栏与新建菜单")
                    }
                    #endif
                    Button { feature.showPermissions() } label: {
                        Label("授权小窗",systemImage:"macwindow.on.rectangle")
                    }.help("点开置顶小窗，或直接拖此按钮到辅助功能列表")
                        .onDrag { FinderPermissionHelper.provider(for:Bundle.main.bundleURL) }
                        .accessibilityIdentifier("finderPermissionWindow")
                    Button("刷新状态") { feature.refresh(inspectingSettings:true) }.buttonStyle(.plain).foregroundStyle(Color.jade)
                }
                FinderPermissionRows(feature:feature)
            }
            if !feature.addressNote.isEmpty {
                Text(feature.addressNote).font(.callout).foregroundStyle(Color.amber).fixedSize(horizontal:false,vertical:true)
            }
            if !feature.note.isEmpty {
                Text(feature.note).font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
            }
            section {
                HStack {
                    Text("新建文件模板").fontWeight(.semibold)
                    Spacer()
                    Button { edit = FinderTemplate("","txt") } label: { Label("添加模板",systemImage:"plus") }
                        .disabled(opts.templates.count >= 48)
                }
                ForEach(opts.templates) { item in
                    if let index = opts.templates.firstIndex(of:item) {
                        Divider()
                        HStack(spacing:9) {
                            Toggle("显示 " + item.name,isOn:Binding(get:{ item.visible },set:{ value in
                                feature.change { $0.templates[index].visible = value }
                            })).toggleStyle(.checkbox).labelsHidden()
                            Text(item.name).lineLimit(1)
                            Text("." + item.suffix).font(.system(.caption,design:.monospaced)).foregroundStyle(Color.muted)
                            Spacer()
                            Button { move(index,-1) } label: { Image(systemName:"chevron.up") }
                                .disabled(index == 0).help("上移")
                            Button { move(index,1) } label: { Image(systemName:"chevron.down") }
                                .disabled(index+1 == opts.templates.count).help("下移")
                            Button("编辑") { edit = item }
                            if !item.builtIn {
                                Button { feature.change { $0.templates.removeAll { $0.id == item.id } } } label: {
                                    Image(systemName:"trash").foregroundStyle(Color.coral)
                                }.help("移除自定义模板")
                            }
                        }.buttonStyle(.borderless)
                    }
                }
            }.disabled(!opts.enabled || !opts.newFile)
        }
    }

    private func move(_ index: Int, _ step: Int) {
        feature.change { value in
            guard value.templates.indices.contains(index+step) else { return }
            value.templates.swapAt(index,index+step)
        }
    }

    private func section<Content: View>(@ViewBuilder _ body: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:11,content:body)
            .frame(maxWidth:.infinity,alignment:.leading).padding(15)
            .background(FinderFeature.isLab ? Color(nsColor:.controlBackgroundColor) : Color.surface,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).stroke(Color.line,lineWidth:0.65))
    }
}

private struct FinderPermissionRows: View {
    @ObservedObject var feature: FinderFeature
    var body: some View {
        let opts = feature.options
        return VStack(alignment:.leading,spacing:10) {
            permission("辅助功能","跟随访达窗口",feature.accessibility ? "已允许" : "前往设置",
                       ok:feature.accessibility,available:opts.showsAddress,action:feature.requestAccessibility)
            permission("自动化","在原窗口跳转",automationTitle,ok:feature.automation == noErr,
                       available:opts.showsAddress,action:feature.requestAutomation)
            if FinderFeature.hasExtension {
                permission("访达扩展","空白处显示菜单",feature.menuEnabled ? "已启用" : "管理扩展",
                           ok:feature.menuEnabled,available:opts.enabled && opts.newFile,action:feature.manageMenu)
            } else {
                Text("当前签名未启用访达扩展，可在顶部地址栏点「＋」新建文件。")
                    .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private var automationTitle: String {
        switch feature.automation {
        case 0: return "已允许"
        case -1743: return "前往设置"
        case -1744: return "请求授权"
        default: return "检查权限"
        }
    }

    private func permission(_ name: String, _ why: String, _ button: String, ok: Bool, available: Bool,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing:9) {
            Image(systemName:ok ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ok ? Color.jade : Color.muted)
            Text(name).frame(width:74,alignment:.leading)
            Text(why).font(.callout).foregroundStyle(Color.muted)
            Spacer()
            if ok { Text(button).foregroundStyle(Color.jade).font(.callout) }
            else { Button(button,action:action).disabled(!available) }
        }.frame(minHeight:21)
    }
}

final class FinderPermissionPanel: NSPanel {
    init() {
        super.init(contentRect:NSRect(x:0,y:0,width:384,height:240),
                   styleMask:[.titled,.closable,.utilityWindow],backing:.buffered,defer:false)
        title = "访达+ · 授权助手"
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
        setFrameAutosaveName("Jarvis Finder Permissions")
    }

    func show(for feature: FinderFeature) {
        if !(contentView is NSHostingView<FinderPermissionHelper>) {
            let host = NSHostingView(rootView:FinderPermissionHelper(feature:feature))
            contentView = host
            setContentSize(host.fittingSize)
            if !setFrameUsingName("Jarvis Finder Permissions") { center() }
        }
        feature.refresh(inspectingSettings:true)
        makeKeyAndOrderFront(nil)
    }

    override func close() {
        super.close()
        contentView = nil
    }
}

struct FinderPermissionHelper: View {
    @ObservedObject var feature: FinderFeature
    private var icon: NSImage {
        #if DEBUG
        if Bundle.main.bundleURL.pathExtension != "app",
           let image = NSImage(contentsOf:Artwork.resources.deletingLastPathComponent().appendingPathComponent("Mobile/Phone/Assets.xcassets/AppIcon.appiconset/JarvisWatch.png")) {
            return image
        }
        #endif
        return NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:12) {
                Image(nsImage:icon)
                    .resizable().frame(width:52,height:52)
                VStack(alignment:.leading,spacing:4) {
                    Label("拖动 Jarvis Island",systemImage:"hand.draw").font(.headline)
                    Text("拖到「辅助功能」列表，再打开开关。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:"arrow.up.right").foregroundStyle(.secondary)
            }.padding(10)
                .background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).stroke(.secondary.opacity(0.4),
                    style:StrokeStyle(lineWidth:1,dash:[4,4])))
                .contentShape(Rectangle())
                .onDrag { Self.provider(for:Bundle.main.bundleURL) }
                .accessibilityIdentifier("dragApplication")
            FinderPermissionRows(feature:feature)
            Divider()
            HStack {
                Button("辅助功能设置",action:feature.requestAccessibility)
                Button("定位应用") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                Spacer()
                Button("刷新状态") { feature.refresh(inspectingSettings:true) }
            }
        }.padding(16).frame(width:394).fixedSize(horizontal:false,vertical:true)
            .onReceive(NotificationCenter.default.publisher(for:NSWindow.didBecomeKeyNotification)) { note in
                if note.object is FinderPermissionPanel { feature.refresh(inspectingSettings:true) }
            }
    }

    static func provider(for app: URL) -> NSItemProvider {
        let provider = NSItemProvider(object:app as NSURL)
        provider.suggestedName = app.lastPathComponent
        return provider
    }
}

private struct TemplateEditor: View {
    @State var item: FinderTemplate
    var save: (FinderTemplate) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text("文件模板").font(.title3.weight(.semibold))
            HStack {
                TextField("名称",text:$item.name)
                Text(".")
                TextField("扩展名",text:$item.suffix).frame(width:92).disabled(item.builtIn)
            }
            if item.office { Text("使用内置的空白 Office 文档。").foregroundStyle(.secondary) }
            else {
                Text("初始内容").font(.callout)
                TextEditor(text:$item.content).font(.system(.body,design:.monospaced)).frame(height:145)
            }
            Text(item.valid ? item.filename + "." + item.suffix : "请输入有效名称和小写扩展名。自定义模板仅支持纯文本。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save(item); dismiss() }.disabled(!item.valid).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:418)
    }
}
