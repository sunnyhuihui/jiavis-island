#!/bin/bash
# A retired lab falls back to the integrated app. Never change system permissions.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/FinderLab.noindex/Jarvis Island.app"
installed="$HOME/Applications/Jarvis Island.app"
if [[ ! -e "$app" && -d "$installed/Contents/PlugIns/JarvisFinder.appex" ]]; then
    /usr/bin/codesign --verify --strict --deep "$installed"
    [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$installed/Contents/Info.plist")" == app.jiavis.island ]] || exit 1
    echo '访达+ 已整合进 Jarvis Island。可在菜单栏选择「访达+ 设置…」。'
    if ! /usr/bin/pgrep -u "$UID" -x jiavis-island >/dev/null; then
        /usr/bin/open "$installed" --args --finder-settings
    fi
    exit 0
fi
if [[ ! -x "$app/Contents/MacOS/jiavis-island" ]]; then
    echo '尚未构建访达原型，请先在工程目录运行 python3.11 scripts/finder-lab.py。'
    exit 1
fi
/usr/bin/codesign --verify --strict --deep "$app"
id="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")"
[[ "$id" == app.jiavis.island.finderlab ]] || { echo '原型标识不匹配，已停止。'; exit 1; }
echo '开关在窗口顶部和菜单栏「访达增强」。关闭设置窗口后仍可使用，结束时选「退出访达试用」。'
/usr/bin/open "$app"
