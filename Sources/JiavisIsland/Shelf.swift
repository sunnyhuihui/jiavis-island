import SwiftUI
import AppKit
import IslandCore

struct ShelfList: View {
    @ObservedObject var model: IslandModel
    var body: some View {
        VStack(spacing: 0) {
            if model.showingHistory { RecentShelf(model:model) }
            else if model.shelf.isEmpty {
                Button { model.chooseFiles() } label: {
                    VStack(spacing: 12) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 36, weight: .light)).foregroundStyle(Color.lavender)
                        Text("拖入文件、文件夹或网页").font(.system(size: 15, weight: .semibold))
                        Text("也可以点这里从访达选择").font(.system(size: 12)).foregroundStyle(Color.muted)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.lavender.opacity(0.035), in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.lavender.opacity(0.35),
                                                                                style: StrokeStyle(lineWidth: 1, dash: [5])))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 18).padding(.top, 13)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.shelf) { item in ShelfRow(item: item, model: model) }
                    }.padding(.horizontal, 10).padding(.vertical, 6)
                }
                Divider().overlay(Color.line).padding(.horizontal, 20)
            }
            if !model.showingHistory {
                HStack(spacing:10) {
                    Button { model.openHistory() } label: {
                        Label("历史暂存",systemImage:"clock.arrow.circlepath").foregroundStyle(Color.lavender)
                    }.buttonStyle(.plain)
                    Text("移除引用不影响原件")
                    Spacer()
                    if !model.shelf.isEmpty {
                        Button("清空未固定项") {
                            let alert = NSAlert()
                            alert.messageText = "移除所有未固定的引用？"
                            alert.informativeText = "原文件会保留在当前位置。"
                            alert.addButton(withTitle: "移除")
                            alert.addButton(withTitle: "取消")
                            model.busy = true
                            activate()
                            if alert.runModal() == .alertFirstButtonReturn {
                                model.changeShelf { try model.library.update(model.shelf.filter(\.pinned)) }
                            }
                            model.busy = false
                        }.buttonStyle(.plain).disabled(model.shelf.allSatisfy(\.pinned))
                    }
                }.font(.system(size: 12)).foregroundStyle(Color.muted).padding(.horizontal, 22).frame(height: 45)
            }
        }
    }
}

private struct ShelfRow: View {
    let item: ShelfItem
    @ObservedObject var model: IslandModel
    @State private var hover = false
    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 11) {
                TargetIcon(target: item.target, size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.target.title).font(.system(size: 13, weight: .medium)).truncationMode(.middle)
                    Text(item.target.subtitle).font(.system(size: 11)).foregroundStyle(Color.muted).truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }.lineLimit(1).frame(height: 50)
                .overlay {
                    DragSurface(item: item.target, model: model)
                        .help("点击打开，拖到其他应用即可复制")
                }
            if item.target.kind == .file {
                IconButton("eye", "快速预览") {
                    guard let url = item.target.resolve() else { model.report(ShortcutError.missing.localizedDescription); return }
                    model.preview.show(url)
                }
            }
            IconButton("doc.on.doc", "复制到剪贴板") {
                guard let url = item.target.resolve() else { model.report(ShortcutError.missing.localizedDescription); return }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                if url.isFileURL { pasteboard.writeObjects([url as NSURL]) }
                else { pasteboard.setString(url.absoluteString, forType: .string) }
                model.report("已复制")
            }
            if item.target.kind != .website {
                IconButton("magnifyingglass", "在访达中显示") {
                    guard let url = item.target.resolve() else { model.report(ShortcutError.missing.localizedDescription); return }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            IconButton(item.pinned ? "pin.fill" : "pin", item.pinned ? "取消固定" : "固定到顶部",
                       selected: item.pinned, tint: .lavender) { model.pin(item) }
            IconButton("xmark", "移除引用") { model.remove(item) }
        }.padding(.horizontal, 10).frame(height: 55)
            .background(Color.letters.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 12))
            .onHover { hover = $0 }
    }
}

/// Restrict outbound Finder drags to copying. The shelf never grants a move or delete operation.
private struct DragSurface: NSViewRepresentable {
    let item: LinkTarget
    let model: IslandModel
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {
        view.item = item
        view.model = model
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel("打开 " + item.title)
        view.setAccessibilityRole(.button)
    }
}

private final class DragView: NSView, NSDraggingSource {
    weak var model: IslandModel?
    var item: LinkTarget?
    private var start: NSPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        _ = accessibilityPerformPress()
    }
    override func accessibilityPerformPress() -> Bool {
        guard let item else { return false }
        do { try openTarget(item); return true }
        catch { model?.report(error.localizedDescription); return false }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let item, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
        self.start = nil
        guard let url = item.resolve() else { model?.report(ShortcutError.missing.localizedDescription); return }
        let drag = NSDraggingItem(pasteboardWriter: url as NSURL)
        let point = convert(event.locationInWindow, from: nil)
        let icon = url.isFileURL ? IconCache.icon(at: url) : NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        drag.setDraggingFrame(NSRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36), contents: icon)
        model?.busy = true
        beginDraggingSession(with: [drag], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        model?.busy = false
        if model?.locked == false { model?.close() }
    }
}
