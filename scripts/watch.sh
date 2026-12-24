#!/bin/bash
# Build only on the simulator by default. Never signs into an account or registers a device.
set -euo pipefail
cd "$(dirname "$0")/.."
mode="$1"
derived="$PWD/.build/JarvisWatch"
project=(-project Watch/JarvisWatch.xcodeproj -scheme JarvisWatch -derivedDataPath "$derived")
mkdir -p .build
if [[ "$mode" == archive ]]; then
    version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
    archive="$PWD/dist/Archives.noindex/Jarvis-Watch-$version-unsigned.xcarchive"
    mkdir -p dist/Archives.noindex
    xcodebuild -quiet "${project[@]}" -configuration Release -destination 'generic/platform=watchOS' \
        -archivePath "$archive" CODE_SIGNING_ALLOWED=NO archive
    package="$archive/Products/Applications/Jarvis.app"
    watch="$package/Watch/JarvisWatch.app"
    bundle_value() { /usr/libexec/PlistBuddy -c "Print $2" "$1/Info.plist"; }
    test "$(bundle_value "$package" ITSWatchOnlyContainer)" = true
    test "$(bundle_value "$watch" WKWatchOnly)" = true
    test "$(bundle_value "$watch" CFBundleIdentifier)" = "$(bundle_value "$package" CFBundleIdentifier).watchkitapp"
    for item in "$package" "$watch"; do
        test "$(bundle_value "$item" CFBundleShortVersionString)" = "$version"
        test "$(bundle_value "$item" CFBundleVersion)" = "$(bundle_value Resources CFBundleVersion)"
    done
    plutil -lint "$watch/PrivacyInfo.xcprivacy"
    test -s "$watch/Assets.car" && test -s "$watch/PrivacyInfo.xcprivacy" && test -x "$watch/JarvisWatch"
    lipo -archs "$watch/JarvisWatch"
    echo "Unsigned device archive for inspection only: $archive"
    exit 0
fi
if [[ "$mode" == build ]]; then
    xcodebuild -quiet "${project[@]}" -configuration Debug -destination 'generic/platform=watchOS Simulator' build
    exit 0
fi
case "$mode" in test|demo) ;; *) echo 'usage: watch.sh build|archive|test|demo' >&2; exit 64 ;; esac
watch="${WATCH_UDID:-}"
if [[ -z "$watch" ]]; then
    # Reuse a dedicated Jarvis simulator, leaving existing paired devices untouched.
    watch=$(xcrun simctl list devices available -j | python3 -c '
import json,subprocess,sys
devices=json.load(sys.stdin)["devices"]
available=[d for key,rows in devices.items() if "watchOS-" in key for d in rows]
if not available:sys.exit("Install a watchOS Simulator runtime in Xcode → Settings → Components.")
existing=next((d for d in available if d["name"]=="Jarvis Watch QA"),None)
if existing:print(existing["udid"])
else:
    model=next((d for d in available if "46mm" in d["name"]),available[0])
    print(subprocess.check_output(["xcrun","simctl","create","Jarvis Watch QA",model["deviceTypeIdentifier"]],text=True).strip())
')
fi
xcrun simctl bootstatus "$watch" -b
project+=(-configuration Debug -destination "id=$watch")
if [[ "$mode" == demo ]]; then
    xcodebuild -quiet "${project[@]}" build
    xcrun simctl install "$watch" "$derived/Build/Products/Debug-watchsimulator/JarvisWatch.app"
    xcrun simctl launch --terminate-running-process "$watch" app.jiavis.wrist.watchkitapp --demo
    developer="${DEVELOPER_DIR:-$(xcode-select -p)}"
    if [[ -d "$developer/../Applications/DeviceHub.app" ]]; then
        open "$developer/../Applications/DeviceHub.app"
        echo "In Device Hub, select the running Jarvis Watch simulator ($watch)."
    else
        open "$developer/Applications/Simulator.app" --args -CurrentDeviceUDID "$watch"
    fi
    exit 0
fi

swift build
bin="$(swift build --show-bin-path)"
testID=JarvisWatchUITests/JarvisWatchUITests/testLoopback
project+=(-parallel-testing-enabled NO)
xcodebuild -quiet "${project[@]}" -skip-testing:"$testID" test
log="$(mktemp "$PWD/.build/watch-test.XXXXXX")"
"$bin/jiavis-island" --watch-simulator >"$log" 2>&1 &
peer=$!
trap 'if kill -0 "$peer" 2>/dev/null; then kill -TERM "$peer"; fi' EXIT
for step in {1..100}; do
    if grep -q WATCH_FIXTURE_READY "$log"; then break; fi
    sleep 0.1
done
grep -q WATCH_FIXTURE_READY "$log" || { cat "$log"; exit 1; }
xcodebuild -quiet "${project[@]}" -only-testing:"$testID" test
cat "$log"
grep -q 'Watch → Codex · allow' "$log"
grep -q 'Watch → Claude Code · deny' "$log"
wait "$peer"
trap - EXIT
echo 'Watch UI, notifications and TLS Hook round trip verified.'
