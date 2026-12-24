#!/bin/bash
# After integration the installed Mac app also serves the mobile workbench.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/dist/Jarvis-Mobile.noindex/Jarvis Island.app"
if [[ ! -e "$app" && -d "$HOME/Applications/Jarvis Island.app/Contents/PlugIns/JarvisFinder.appex" ]]; then
    app="$HOME/Applications/Jarvis Island.app"
fi
test -x "$app/Contents/MacOS/jiavis-island" || { echo "请先运行 python3 scripts/mobile-mac.py 构建预览版。"; exit 1; }
codesign --verify --strict --deep "$app"
export PREVIEW_JARVIS_PATH="$app"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift - <<'SWIFT'
import AppKit
let file = FileManager.default
let installed = file.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
let preview = URL(fileURLWithPath:ProcessInfo.processInfo.environment["PREVIEW_JARVIS_PATH"]!).standardizedFileURL
let id = "app.jiavis.island"
guard Bundle(url:preview)?.bundleIdentifier == id else { exit(1) }
for current in NSRunningApplication.runningApplications(withBundleIdentifier:id) {
    guard let url = current.bundleURL?.standardizedFileURL else { exit(1) }
    if url == preview { print("Jarvis Island 已打开，从菜单栏进入设置 → iPhone 或访达+。"); exit(0) }
    guard ["Jarvis Island.app","jiavis-island.app"].map({installed.appendingPathComponent($0).standardizedFileURL}).contains(url)
    else { print("请先退出其他 Jarvis Island 副本。"); exit(1) }
    _ = NSApplication.shared
    let alert = NSAlert()
    alert.messageText = "切换到手机联调版？"
    alert.informativeText = "会正常退出当前 Mac 版。安装文件和配置保留，未处理的确认请先在原应用处理。退出联调版后可重新打开原版。"
    alert.addButton(withTitle:"切换版本")
    alert.addButton(withTitle:"取消")
    NSApplication.shared.activate(ignoringOtherApps:true)
    guard alert.runModal() == .alertFirstButtonReturn else { exit(0) }
    current.terminate()
    let end = Date()+6
    while !current.isTerminated && Date()<end { RunLoop.main.run(until:Date()+0.05) }
    guard current.isTerminated else { print("原应用仍在使用，请稍后重试。"); exit(1) }
}
let task = Process()
task.executableURL = URL(fileURLWithPath:"/usr/bin/open")
task.arguments = [preview.path,"--args","--phone-settings"]
try task.run()
task.waitUntilExit()
exit(task.terminationStatus)
SWIFT
