#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
case "$configuration" in debug|release) ;; *) echo "usage: build.sh [debug|release]" >&2; exit 64;; esac
mkdir -p dist .build
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/jiavis-island.app"
mkdir -p "$app/Contents/"{MacOS,Resources,Helpers}
build_slice() {
    local arch="$1"
    local triple="$arch-apple-macosx13.0"
    # ld 1053.12 can assert in Layout.cpp on optimized SwiftUI binaries.
    if [[ "$configuration" == release ]] && xcrun ld -version_details 2>&1 | grep -q '1053.12'; then
        swift build --triple "$triple" -c "$configuration" --product jiavis-island -Xlinker -ld_classic
    else
        swift build --triple "$triple" -c "$configuration" --product jiavis-island
    fi
    swift build --triple "$triple" -c "$configuration" --product jiavis
    local bin
    bin="$(swift build --triple "$triple" -c "$configuration" --show-bin-path)"
    install -m 755 "$bin/jiavis-island" "$stage/jiavis-island-$arch"
    install -m 755 "$bin/jiavis" "$stage/jiavis-$arch"
}
if [[ "${UNIVERSAL:-0}" == 1 ]]; then
    build_slice arm64
    build_slice x86_64
    lipo -create "$stage"/jiavis-island-{arm64,x86_64} -output "$app/Contents/MacOS/jiavis-island"
    lipo -create "$stage"/jiavis-{arm64,x86_64} -output "$app/Contents/Helpers/jiavis"
else
    arch="$(uname -m)"
    build_slice "$arch"
    mv "$stage/jiavis-island-$arch" "$app/Contents/MacOS/jiavis-island"
    mv "$stage/jiavis-$arch" "$app/Contents/Helpers/jiavis"
fi
if [[ "$configuration" == release ]]; then
    strip -x "$app/Contents/MacOS/jiavis-island" "$app/Contents/Helpers/jiavis"
fi
cp Resources/Info.plist "$app/Contents/"
cp Resources/GUIDE.txt LICENSE "$app/Contents/Resources/"
cp -R integrations Resources/AgentIcons "$app/Contents/Resources/"
find "$app" \( -name .DS_Store -o -name '*.pyc' -o -name __pycache__ \) -delete
cat Sources/JiavisIsland/MascotArt.swift scripts/Icon.swift > "$stage/Icon.swift"
swift "$stage/Icon.swift" "$stage/Island.iconset"
iconutil -c icns "$stage/Island.iconset" -o "$app/Contents/Resources/Island.icns"
identity="${SIGNING_IDENTITY:--}"
args=(--force --sign "$identity" --options runtime)
if [[ "$identity" != - ]]; then args+=(--timestamp); fi
codesign "${args[@]}" "$app/Contents/Helpers/jiavis"
codesign "${args[@]}" "$app"
codesign --verify --strict --deep --verbose=2 "$app"
if [[ -d dist/jiavis-island.app ]]; then
    mv dist/jiavis-island.app "$stage/previous.app"
fi
mv "$app" dist/
echo "Built $PWD/dist/jiavis-island.app"
