import AppKit
import IslandCore
import SwiftUI

struct SelectedKeyFrame: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct PickerLayout {
    let frame: CGRect
    let onRight: Bool
    init(key: CGRect, size: CGSize) {
        onRight = key.midX < size.width / 2
        let width = min(374, max(220, (size.width - key.width) / 2 - 30))
        let height = min(429, size.height - 32)
        let x = onRight ? key.maxX + 14 : key.minX - width - 14
        let y = min(size.height - height - 16, max(16,key.midY - height/2))
        frame = CGRect(x:x,y:y,width:width,height:height)
    }
}

/// The chooser lives in the keyboard window. It cannot end up behind its parent.
struct BindingOverlay: View {
    @ObservedObject var model: Launcher
    let keyRect: CGRect
    let size: CGSize
    private var key: UInt16 { model.pickerKey ?? 0 }

    var body: some View {
        let layout = PickerLayout(key:keyRect,size:size)
        let sheet = layout.frame
        ZStack(alignment:.topLeading) {
            Color.black.opacity(0.39).contentShape(Rectangle()).onTapGesture { model.stopSearch() }
            RoundedRectangle(cornerRadius:model.side * 0.24,style:.continuous)
                .fill(Color.jade.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius:model.side * 0.24).strokeBorder(Color.jade,lineWidth:2))
                .frame(width:keyRect.width + 4,height:keyRect.height + 4)
                .overlay {
                    if model.bindings[key] == nil {
                        Text(Keyboard.keys[key] ?? "").font(.system(size:19,weight:.semibold,design:.rounded))
                            .foregroundStyle(Color.jade)
                    }
                }
                .position(x:keyRect.midX, y:keyRect.midY).allowsHitTesting(false)
            RoundedRectangle(cornerRadius:3).fill(Color(white:0.16))
                .frame(width:18,height:18).rotationEffect(.degrees(45))
                .position(x:layout.onRight ? sheet.minX + 2 : sheet.maxX - 2,y:keyRect.midY)
            VStack(spacing:0) {
                heading
                HStack(spacing:9) {
                    Image(systemName:"magnifyingglass").foregroundStyle(Color.muted)
                    LauncherInput(model:model,picker:true).frame(height:21)
                    if !model.query.isEmpty {
                        IconButton("xmark.circle.fill","清空搜索") {
                            model.pickerField?.stringValue = ""
                            model.query = ""
                            model.focusPicker()
                        }
                    }
                }.padding(.horizontal,11).frame(height:36)
                    .background(.black.opacity(0.30),in:RoundedRectangle(cornerRadius:10))
                    .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.jade.opacity(0.35)))
                    .padding(.horizontal,14)
                if model.pickerKey != nil {
                    list.padding(.vertical,9)
                } else { Spacer() }
                Divider().overlay(Color.line).padding(.horizontal,14)
                shortcuts
            }
            .frame(width:sheet.width,height:sheet.height)
            .background(Color(red:0.12,green:0.13,blue:0.15),in:RoundedRectangle(cornerRadius:19))
            .overlay(RoundedRectangle(cornerRadius:19).strokeBorder(.white.opacity(0.19)))
            .shadow(color:.black.opacity(0.46),radius:18,y:10)
            .position(x:sheet.midX, y:sheet.midY)
        }
    }

    private var heading: some View {
        HStack(spacing:8) {
            Text(Keyboard.keys[key] ?? "").font(.system(size:13,weight:.bold,design:.rounded))
                .frame(width:25,height:25).foregroundStyle(Color.jade)
                .background(Color.jade.opacity(0.12),in:RoundedRectangle(cornerRadius:7))
            Text("绑定应用").font(.system(size:14,weight:.semibold))
            Spacer()
            IconButton("folder.badge.plus","在访达中选择其他应用") { model.choose(.application,key:key,browse:true) }
            if model.indexing {
                ProgressView().controlSize(.small).frame(width:26)
            } else {
                IconButton("arrow.clockwise","刷新应用列表") { model.indexApplications(force:true) }
            }
            IconButton("xmark","返回键盘") { model.stopSearch() }
        }.padding(.horizontal,15).frame(height:51)
    }

    private var list: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing:2) {
                    if model.results.isEmpty {
                        Text(model.indexing ? "正在读取本机应用…" : "未找到应用，可点右上角文件夹手动选择")
                            .font(.system(size:12)).foregroundStyle(Color.muted).padding(.top,44)
                    }
                    ForEach(Array(model.results.enumerated()), id: \.element.location) { index, target in
                        PickerAppRow(item:target, selected:index == model.selection,
                                     running:model.running.contains(target.location),
                                     bound:model.bindings[key]?.location == target.location) {
                            model.select(target)
                        }
                    }
                }.padding(.horizontal,9)
            }.onChange(of: model.selection) { index in
                if model.results.indices.contains(index) { scroll.scrollTo(model.results[index].location) }
            }.onChange(of: model.query) { _ in
                if let first = model.results.first { scroll.scrollTo(first.location, anchor: .top) }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var shortcuts: some View {
        HStack(spacing:15) {
            ForEach([LinkTarget.Kind.file,.folder,.website],id:\.rawValue) { kind in
                Button(kind.rawValue) { model.choose(kind,key:key) }
            }
            if !model.library.shelf.isEmpty {
                Button("暂存区") {
                    let menu = model.shelfMenu(for:key)
                    if menu.popUp(positioning:nil,at:NSEvent.mouseLocation,in:nil) { model.stopSearch() }
                }
            }
            Spacer(minLength:2)
            if model.bindings[key] != nil {
                Button("解除") { model.bind(nil,key:key); model.stopSearch() }.foregroundStyle(Color.coral)
            } else { KeyHint("esc") }
        }.buttonStyle(.plain).foregroundStyle(Color.muted).font(.system(size:12,weight:.medium))
            .padding(.horizontal,18).frame(height:43).lineLimit(1)
    }
}

private struct PickerAppRow: View {
    let item: LinkTarget
    let selected: Bool
    let running: Bool
    let bound: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action:choose) {
            HStack(spacing:10) {
                TargetIcon(target:item,size:32)
                Text(item.title).font(.system(size:13,weight:.medium))
                Spacer(minLength:3)
                if running {
                    Circle().fill(Color.jade).frame(width:5,height:5)
                    Text("运行中").font(.system(size:10)).foregroundStyle(Color.muted).padding(.leading,-6)
                }
                if bound { Image(systemName:"checkmark").foregroundStyle(Color.jade) }
                else if selected { Image(systemName:"return").foregroundStyle(Color.muted) }
            }.lineLimit(1).padding(.horizontal,10).frame(height:45)
                .background(selected ? Color.jade.opacity(0.13) : .white.opacity(hovering ? 0.075 : 0),
                            in:RoundedRectangle(cornerRadius:10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(item.subtitle).onHover { hovering = $0 }
            .accessibilityLabel(item.title + (running ? "，运行中" : "") + (bound ? "，当前绑定" : ""))
    }
}
