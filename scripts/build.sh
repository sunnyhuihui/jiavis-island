#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
case "$configuration" in debug|release) ;; *) echo "usage: build.sh [debug|release]" >&2; exit 64;; esac
if [[ "${JARVIS_CLOUD:-NO}" == YES ]]; then
    if [[ "${SIGNING_IDENTITY:--}" == - || ! -f "${JARVIS_MAC_PROFILE:-}" ]]; then
        echo "CloudKit requires SIGNING_IDENTITY and a matching JARVIS_MAC_PROFILE." >&2
        exit 64
    fi
    : "${JARVIS_CLOUD_ENVIRONMENT:?Set Development or Production explicitly}"
fi
mkdir -p dist/Mac.noindex .build
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Jarvis Island.app"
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
cp -R integrations Resources/AgentIcons Resources/Jarvis01 Resources/FinderTemplates "$app/Contents/Resources/"
find "$app" \( -name .DS_Store -o -name '*.pyc' -o -name __pycache__ \) -delete
swift scripts/Icon.swift "$stage/Island.iconset"
iconutil -c icns "$stage/Island.iconset" -o "$app/Contents/Resources/Island.icns"
identity="${SIGNING_IDENTITY:--}"
timestamp=--timestamp=none
if [[ "$identity" != - && "$identity" != "Apple Development"* ]]; then timestamp=--timestamp; fi
args=(--force --sign "$identity" --options runtime "$timestamp")
codesign "${args[@]}" "$app/Contents/Helpers/jiavis"
if [[ "${JARVIS_CLOUD:-NO}" == YES ]]; then
    container="${JARVIS_CONTAINER_YES:-iCloud.app.jiavis.island}"
    security cms -D -i "$JARVIS_MAC_PROFILE" -o "$stage/profile.plist"
    swift scripts/CloudProfile.swift "$stage/profile.plist" "$stage/Host.entitlements" \
        "$container" "$JARVIS_CLOUD_ENVIRONMENT" app.jiavis.island
    cp "$JARVIS_MAC_PROFILE" "$app/Contents/embedded.provisionprofile"
    plutil -insert JarvisCloudContainer -string "$container" "$app/Contents/Info.plist"
fi
python3 -B scripts/finder_bundle.py "$app" "$identity" "$timestamp"
codesign "${args[@]}" --entitlements "$stage/Host.entitlements" "$app"
codesign --verify --strict --deep --verbose=2 "$app"
product="dist/Mac.noindex/Jarvis Island.app"
if [[ -d "$product" ]]; then
    mv "$product" "$stage/previous.app"
fi
mv "$app" "$product"
echo "Built $PWD/$product"
