#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/test.sh
UNIVERSAL=1 bash scripts/build.sh release
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
name="jiavis-island-$version"
stage="$(mktemp -d "$PWD/.build/release.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="dist/jiavis-island.app"
for exe in "$app/Contents/MacOS/jiavis-island" "$app/Contents/Helpers/jiavis"; do
    lipo "$exe" -verify_arch arm64 x86_64
done
mkdir -p "$stage/volume" "$stage/$name"
ditto --norsrc --noextattr "$app" "$stage/volume/jiavis-island.app"
ln -s /Applications "$stage/volume/Applications"
cp Resources/GUIDE.txt "$stage/volume/使用说明.txt"
hdiutil create -quiet -volname "jiavis-island $version" -srcfolder "$stage/volume" -format UDZO "$stage/$name-universal.dmg"
hdiutil verify -quiet "$stage/$name-universal.dmg"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/$name-universal.zip"
ditto -x -k "$stage/$name-universal.zip" "$stage/extracted"
codesign --verify --strict --deep "$stage/extracted/jiavis-island.app"
"$stage/extracted/jiavis-island.app/Contents/Helpers/jiavis" --help >/dev/null
cp -R .github .gitignore Package.swift README.md LICENSE Makefile Resources Sources Tests docs integrations scripts "$stage/$name/"
find "$stage/$name" \( -name .DS_Store -o -name '*.pyc' -o -name __pycache__ \) -delete
ditto -c -k --norsrc --noextattr --keepParent "$stage/$name" "$stage/$name-source.zip"
mv "$stage/$name"-{universal.dmg,universal.zip,source.zip} dist/
cd dist
shasum -a 256 "$name"-{universal.dmg,universal.zip,source.zip} > SHA256SUMS
shasum -a 256 -c SHA256SUMS
