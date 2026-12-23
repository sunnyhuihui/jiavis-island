#!/bin/bash
# Only open the locally signed Finder lab. Never stop or replace the installed app.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/FinderLab.noindex/Jarvis Island.app"
if [[ ! -x "$app/Contents/MacOS/jiavis-island" ]]; then
    echo '尚未构建访达原型，请先在工程目录运行 python3.11 scripts/finder-lab.py。'
    exit 1
fi
/usr/bin/codesign --verify --strict --deep "$app"
id="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")"
[[ "$id" == app.jiavis.island.finderlab ]] || { echo '原型标识不匹配，已停止。'; exit 1; }
echo '开关在窗口顶部和菜单栏「访达增强」。关闭设置窗口后仍可使用，结束时选「退出访达试用」。'
/usr/bin/open "$app"
