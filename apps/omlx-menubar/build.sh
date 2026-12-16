#!/bin/bash
# Build "oMLX Menu.app" with the Command Line Tools only (run via `pixi run menubar`).
# A menu bar app needs no Xcode project: the bundle is a binary plus Info.plist.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
pixi="${PIXI_EXE:-$(command -v pixi)}"
app="$here/build/oMLX Menu.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
clang -O2 -fobjc-arc -Wall -mmacosx-version-min=13.0 -framework AppKit \
    "$here/main.m" -o "$app/Contents/MacOS/omlx-menubar"

cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>omlx-menubar</string>
    <key>CFBundleIdentifier</key><string>local.omlx.menubar</string>
    <key>CFBundleName</key><string>oMLX Menu</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>OMLXRepository</key><string>$repo</string>
    <key>OMLXPixi</key><string>$pixi</string>
    <key>OMLXPort</key><integer>8000</integer>
</dict>
</plist>
EOF
codesign --force --sign - "$app"
echo "Built $app"
