import AppKit
import SwiftUI
import IslandCore
import UniformTypeIdentifiers

enum DropReader {
    static let types = [UTType.fileURL.identifier, UTType.url.identifier]

    static func bind(_ providers: [NSItemProvider], to code: UInt16, model: Launcher) -> Bool {
        guard !providers.isEmpty, providers.count <= Keyboard.keys.count else {
            model.message = "一次最多拖入 47 项"
            return false
        }
        var entries = Array<LinkTarget?>(repeating:nil,count:providers.count)
        var remaining = entries.count
        for (index,provider) in providers.enumerated() {
            read([provider]) { result in
                guard remaining > 0 else { return }
                switch result {
                case .success(let target): entries[index] = target
                case .failure(let error):
                    remaining = 0
                    model.message = error.localizedDescription
                    return
                }
                remaining -= 1
                if remaining == 0 { model.acceptDrop(entries.compactMap { $0 },at:code) }
            }
        }
        return true
    }

    static func read(_ providers: [NSItemProvider], completion: @escaping (Result<LinkTarget, Error>) -> Void) {
        for provider in providers {
            guard let type = types.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) else {
                completion(.failure(ShortcutError.invalidURL))
                continue
            }
            provider.loadItem(forTypeIdentifier: type, options: nil) { data, _ in
                let url = (data as? URL) ?? (data as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    ?? (data as? String).flatMap { URL(string: $0) }
                let result = Result<LinkTarget, Error> {
                    guard let url else { throw ShortcutError.invalidURL }
                    return url.isFileURL ? try LinkTarget(file: url) : try LinkTarget(website: url.absoluteString)
                }
                DispatchQueue.main.async { completion(result) }
            }
        }
    }
}

struct LauncherView: View {
    @ObservedObject var model: Launcher

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 42).padding(.top, 22).padding(.horizontal, 27)
            if model.searching { searchResults.padding(.vertical, 14) }
            else { keyboard.frame(maxHeight: .infinity) }
            Rectangle().fill(Color.line).frame(height: 1).padding(.horizontal, 26)
            footer.frame(height: 55).padding(.horizontal, 29)
        }
        .overlayPreferenceValue(SelectedKeyFrame.self) { anchor in
            GeometryReader { space in
                let rect = anchor.map { space[$0] } ?? .zero
                BindingOverlay(model:model, keyRect:rect, size:space.size)
                    .opacity(model.pickerKey == nil ? 0 : 1)
                    .allowsHitTesting(model.pickerKey != nil)
                    .accessibilityHidden(model.pickerKey == nil)
                    .onChange(of:model.pickerKey) { _ in model.focusPicker() }
            }
        }
        .foregroundStyle(Color.letters)
        .background {
            ZStack {
                Color.ink
                LinearGradient(colors: [.white.opacity(0.046), .clear], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [.jade.opacity(0.085), .clear], center: .topLeading, startRadius: 0, endRadius: 430)
                RadialGradient(colors: [.lavender.opacity(0.085), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 440)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Color.letters.opacity(0.19), lineWidth: 1))
        .tint(.jade)
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 10) {
                JarvisLogo(book:model.artwork,size:31)
                Text("jiavis-island").font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer()
                if !model.searching {
                    Button { model.editing.toggle(); model.message = "" } label: {
                        Label(model.editing ? "完成" : "编辑", systemImage: model.editing ? "checkmark" : "slider.horizontal.3")
                            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 13).frame(height: 32)
                            .foregroundStyle(model.editing ? Color.ink : Color.letters.opacity(0.9))
                            .background(model.editing ? Color.jade : Color.letters.opacity(0.075), in: Capsule())
                    }.buttonStyle(.plain)
                }
                IconButton("gearshape", "设置", size: 31) { model.hide(); model.onSettings() }
                IconButton("xmark", "关闭", size: 30) { model.hide() }
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium))
                LauncherInput(model: model).frame(height: 21)
                if model.searching {
                    IconButton("xmark.circle.fill", "返回键盘") { model.stopSearch() }
                } else {
                    KeyHint("空格")
                }
            }.padding(.horizontal, 14).frame(minWidth: 228, idealWidth: 292, maxWidth: 310, minHeight: 40)
                .foregroundStyle(model.searching ? Color.letters : Color.muted)
                .background(Color.adaptive(0xFFFFFF,0x0C0D11), in: Capsule())
                .overlay(Capsule().stroke(model.searching ? .jade.opacity(0.7) : Color.line))
                .contentShape(Capsule()).onTapGesture { if !model.searching { model.startSearch() } }
        }
    }

    private var keyboard: some View {
        VStack(alignment: .leading, spacing: model.gap) {
            ForEach(Keyboard.rows.indices, id: \.self) { row in
                HStack(spacing: model.gap) {
                    ForEach(Keyboard.rows[row], id: \.self) { code in
                        KeyCap(model: model, code: code)
                    }
                }.padding(.leading, Launcher.rowOffsets[row] * (model.side + model.gap))
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 9) {
            if !model.message.isEmpty {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.amber)
                Text(model.message).foregroundStyle(Color.letters)
                IconButton("xmark", "知道了") { model.message = "" }
            } else if model.searching {
                KeyHint("↑ ↓"); Text("选择"); KeyHint("↩"); Text("打开")
            } else if let key = model.dropTarget {
                KeyHint(Keyboard.keys[key] ?? "")
                Text(model.bindings[key] == nil ? "松开移到这里" : "松开互换两个键位").foregroundStyle(Color.jade)
            } else if let key = model.hovered {
                let direct = !model.editing && model.optionActions[key] != nil
                KeyHint((direct ? "⌥ " : "") + (Keyboard.keys[key] ?? ""))
                if !model.editing && model.optionActions[key] == .windows && model.bindings[key] == nil {
                    Text(model.frontName.isEmpty ? "当前应用" : model.frontName).foregroundStyle(Color.letters)
                    if let count = model.windowCount { Text("当前桌面 \(count) 个窗口") }
                    Text("查看所有窗口")
                } else if let item = model.bindings[key] {
                    Text(item.title).foregroundStyle(Color.letters)
                    Text(item.subtitle).truncationMode(.middle)
                } else { Text("点击选择应用、文件、文件夹或网页") }
            } else {
                Circle().fill(Color.jade).frame(width: 6, height: 6)
                if model.editing { Text("从访达拖入应用，拖动键帽互换 · 编辑时窗口保持在前") }
                else if model.optionActions.values.contains(where: { $0 != .windows }) {
                    KeyHint("⌥ + 键位")
                    Text("直达 / 隐藏  ·  拖入应用或拖动换位")
                } else { Text("按键启动  ·  右键编辑  ·  拖入文件绑定") }
            }
            Spacer(minLength: 12)
            if !model.searching {
                Text("\(model.bindings.count) / \(Keyboard.keys.count) 已绑定").monospacedDigit()
                Rectangle().fill(Color.line).frame(width: 1, height: 14).padding(.horizontal, 5)
            }
            KeyHint("esc")
            Text(model.editing || model.searching ? "返回" : "关闭")
        }.font(.system(size: 12)).foregroundStyle(Color.muted).lineLimit(1)
    }

    private var searchResults: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 3) {
                    if model.results.isEmpty {
                        Text("未找到匹配项").foregroundStyle(Color.muted).padding(.top, 60)
                    }
                    ForEach(Array(model.results.enumerated()), id: \.element.location) { index, item in
                        Button { model.launch(item) } label: {
                            HStack(spacing: 13) {
                                TargetIcon(target: item, size: 36)
                                Text(item.title).font(.system(size: 14, weight: .medium))
                                Text(item.subtitle).foregroundStyle(Color.muted).font(.system(size: 12)).truncationMode(.middle)
                                Spacer()
                                if let key = model.bindings.first(where: { $0.value.location == item.location })?.key {
                                    KeyHint(Keyboard.keys[key] ?? "")
                                } else if model.library.shelf.contains(where: { $0.target.location == item.location }) {
                                    Label("暂存区", systemImage: "tray").font(.system(size: 11)).foregroundStyle(Color.lavender)
                                }
                                if index == model.selection { Image(systemName: "return").foregroundStyle(Color.jade) }
                            }.lineLimit(1).padding(.horizontal, 14).frame(height: 48)
                                .background(index == model.selection ? Color.jade.opacity(0.12) : .clear,
                                            in: RoundedRectangle(cornerRadius: 12)).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 25)
            }.onChange(of: model.selection) { index in
                if model.results.indices.contains(index) { scroll.scrollTo(model.results[index].location) }
            }.onChange(of: model.query) { _ in
                if let first = model.results.first { scroll.scrollTo(first.location, anchor: .top) }
            }
        }
    }
}

/// Keep one AppKit field mounted. Space can focus it synchronously, before the next keystroke.
struct LauncherInput: NSViewRepresentable {
    let model: Launcher
    var picker = false

    final class Field: NSTextField, NSTextFieldDelegate {
        weak var launcher: Launcher?
        override func mouseDown(with event: NSEvent) {
            launcher?.startSearch()
            super.mouseDown(with: event)
        }
        func controlTextDidChange(_ obj: Notification) {
            if launcher?.hasInput == false { launcher?.startSearch() }
            launcher?.query = stringValue
        }
    }

    func makeNSView(context: Context) -> NSTextField {
        let input = Field(frame: .zero)
        input.launcher = model
        input.delegate = input
        input.isBezeled = false
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = .systemFont(ofSize: 15)
        input.textColor = .labelColor
        input.cell?.usesSingleLineMode = true
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        input.setAccessibilityLabel(picker ? "绑定应用搜索" : "搜索应用、绑定与暂存项")
        if picker { model.pickerField = input } else { model.searchField = input }
        return input
    }

    func updateNSView(_ input: NSTextField, context: Context) {
        let value = picker ? "应用名、拼音或首字母" : model.searching ? "输入名称或拼音" : "搜索应用、绑定与暂存项"
        if input.placeholderAttributedString?.string != value {
            input.placeholderAttributedString = NSAttributedString(string: value, attributes: [
                .foregroundColor: NSColor(white: 0.69, alpha: 1), .font: NSFont.systemFont(ofSize: 14)
            ])
        }
    }
}

private struct KeyCap: View {
    // Snapshot only the inputs that change this key. Typing into either search
    // field must not invalidate every key's image, drag source and context menu.
    let model: Launcher
    let code: UInt16
    let item: LinkTarget?
    let side: CGFloat
    let selected: Bool
    let editing: Bool
    let hover: Bool
    let shelf: [ShelfItem]
    let overview: Bool
    let windowCount: Int?
    @State private var dropping = false

    init(model: Launcher, code: UInt16) {
        self.model = model
        self.code = code
        item = model.bindings[code]
        side = model.side
        selected = model.pickerKey == code
        editing = model.editing
        hover = (model.dropTarget ?? model.hovered) == code
        shelf = model.library.shelf
        overview = item == nil && !editing && model.optionActions[code] == .windows
        windowCount = overview ? model.windowCount : nil
    }

    private var label: String { Keyboard.keys[code] ?? "" }
    private var emphasis: Bool { hover || dropping }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: side * 0.23, style: .continuous) }

    var body: some View {
        content
            .anchorPreference(key:SelectedKeyFrame.self, value:Anchor<CGRect>.Source.bounds) { anchor in
                selected ? anchor : nil
            }
            .onTapGesture { model.press(code) }
            .onHover { over in
                if over && model.hovered != code { model.hovered = code }
                else if !over && model.hovered == code { model.hovered = nil }
            }
            .contextMenu { bindingMenu }
            .onDrop(of: DropReader.types, isTargeted:$dropping) { items in
                DropReader.bind(items,to:code,model:model)
            }
            .help(overview ? "显示当前应用的所有窗口  ⌥ " + label : item.map { $0.title + " · " + $0.subtitle } ?? "绑定到 " + label)
            .accessibilityElement(children: .ignore).accessibilityLabel(overview ? "当前应用窗口" : label + " " + (item?.title ?? "未绑定"))
            .accessibilityValue(windowCount.map { "当前桌面 \($0) 个窗口" } ?? "")
            .accessibilityAddTraits(.isButton).accessibilityAction { model.press(code) }
    }

    @ViewBuilder private var bindingMenu: some View {
        if model.optionActions[code] == .windows {
            Button("显示当前应用的所有窗口") { model.perform(.windows) }
            Divider()
        }
        ForEach([LinkTarget.Kind.application, .file, .folder, .website], id: \.rawValue) { kind in
            Button("绑定" + kind.rawValue + "…") {
                DispatchQueue.main.async { model.choose(kind, key: code) }
            }
        }
        if !shelf.isEmpty {
            Menu("从暂存区绑定") {
                ForEach(shelf) { row in
                    Button(model.shelfLabel(row.target)) { model.bind(row.target, key: code) }
                }
            }
        }
        if let item {
            Divider()
            Button("打开" + item.kind.rawValue) { model.launch(item) }
            Button("解除绑定") { model.bind(nil, key: code) }
        }
    }

    // Internal moves stay in this keyboard. No delayed pasteboard round trip,
    // exported key identifiers or dependence on Option changing copy semantics.
    @ViewBuilder private var content: some View {
        if item != nil {
            cap.highPriorityGesture(DragGesture(minimumDistance:5)
                .onChanged { event in
                    let next = model.dropKey(from:code,point:event.location)
                    if model.dropTarget != next { model.dropTarget = next }
                }
                .onEnded { event in
                    model.move(from:code,to:model.dropKey(from:code,point:event.location))
                })
        } else { cap }
    }

    private func compactTitle(_ entry: LinkTarget) -> String {
        guard entry.kind == .application else { return entry.title }
        switch entry.title {
        case "Visual Studio Code": return "VS Code"
        case "QuickTime Player": return "QuickTime"
        case "Google Chrome": return "Chrome"
        default: return entry.title
        }
    }

    private var cap: some View {
        ZStack {
            shape.fill(Color.letters.opacity(0.08)).offset(y: 2)
            shape.fill(item == nil ? Color.adaptive(0xEDF0F5,0x1B1C23) : Color.adaptive(0xFFFFFF,0x282A33))
            shape.fill(LinearGradient(colors: [Color.letters.opacity(0.045), .clear], startPoint: .top, endPoint: .bottom))
            shape.fill(Color.jade.opacity(emphasis ? 0.11 : 0))
            shape.strokeBorder(emphasis ? Color.jade.opacity(0.85) : Color.letters.opacity(item == nil ? 0.07 : 0.15))
            if let item {
                VStack(spacing: 1) {
                    TargetIcon(target: item, size: side * 0.63)
                    Text(compactTitle(item)).font(.system(size: min(11, side * 0.155), weight: .medium))
                        .minimumScaleFactor(0.88)
                        .lineLimit(1).truncationMode(.tail).padding(.horizontal, 5).foregroundStyle(Color.letters.opacity(0.85))
                }.offset(y: 4)
                Text(label).font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(emphasis ? Color.jade : Color.letters.opacity(0.77))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 6).padding(.leading, 8)
                if editing {
                    Image(systemName: "pencil.circle.fill").font(.system(size: 14)).foregroundStyle(Color.jade)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(6)
                }
            } else if overview {
                VStack(spacing: max(4, side * 0.08)) {
                    Image(systemName:"macwindow.on.rectangle")
                        .font(.system(size:side * 0.37,weight:.medium)).foregroundStyle(Color.jade)
                    Text("应用窗口").font(.system(size:min(11,side * 0.155), weight:.medium))
                        .foregroundStyle(Color.letters.opacity(0.85))
                }.offset(y:7)
                HStack {
                    Text(label).font(.system(size:12, weight:.bold, design:.rounded))
                    Spacer()
                    if let windowCount {
                        Text("\(windowCount)").font(.system(size:10,weight:.bold,design:.rounded)).monospacedDigit()
                            .padding(.horizontal,4).frame(minWidth:15,minHeight:15)
                            .background(Color.jade.opacity(0.16), in:Capsule())
                    }
                }.foregroundStyle(Color.jade).padding(.horizontal,7).padding(.top,5)
                    .frame(maxHeight:.infinity,alignment:.top)
            } else {
                Text(label).font(.system(size: 19, weight: .semibold, design: .rounded))
                    .foregroundStyle(emphasis ? Color.jade : Color.letters.opacity(0.43))
                if emphasis || editing {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.jade)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
                }
            }
        }.frame(width: side, height: side + 8)
            .contentShape(Rectangle()).offset(y: emphasis && !selected ? -2 : 0).animation(.easeOut(duration: 0.1), value: emphasis)
    }
}
