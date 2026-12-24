#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${SIGNING_IDENTITY:-}" == "Apple Development"* ]]; then
    echo "Use Apple Development only for local builds. Release with Developer ID or as an ad-hoc preview." >&2
    exit 64
fi
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
name="jiavis-island-$version"
mkdir -p .build
stage="$(mktemp -d "$PWD/.build/release.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
python3 -B scripts/release_source.py --zip "$stage/$name-source.zip"
bash scripts/test.sh
UNIVERSAL=1 bash scripts/build.sh release
app="dist/Mac.noindex/Jarvis Island.app"
for exe in "$app/Contents/MacOS/jiavis-island" "$app/Contents/Helpers/jiavis"; do
    # Some toolchains treat a second architecture as a second input file.
    lipo "$exe" -verify_arch arm64
    lipo "$exe" -verify_arch x86_64
done
mkdir -p "$stage/volume"
ditto --norsrc --noextattr "$app" "$stage/volume/Jarvis Island.app"
ln -s /Applications "$stage/volume/Applications"
cp Resources/GUIDE.txt "$stage/volume/使用说明.txt"
cp Resources/Install.html "$stage/volume/首次打开.html"
hdiutil create -quiet -volname "jiavis-island $version" -srcfolder "$stage/volume" -format UDZO "$stage/$name-universal.dmg"
hdiutil verify -quiet "$stage/$name-universal.dmg"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/$name-universal.zip"
ditto -x -k "$stage/$name-universal.zip" "$stage/extracted"
codesign --verify --strict --deep "$stage/extracted/Jarvis Island.app"
"$stage/extracted/Jarvis Island.app/Contents/Helpers/jiavis" --help >/dev/null
mv "$stage/$name"-{universal.dmg,universal.zip,source.zip} dist/
cd dist
shasum -a 256 "$name"-{universal.dmg,universal.zip,source.zip} > SHA256SUMS
shasum -a 256 -c SHA256SUMS
