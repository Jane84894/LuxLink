#!/bin/sh
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
APP="${1:-$HERE/build/LuxLink-Mac-Bridge.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/mac"
swiftc -target arm64-apple-macosx26.0 -swift-version 5 -parse-as-library -O \
  -framework SwiftUI -framework AppKit "$HERE/PairingApp.swift" -o "$APP/Contents/MacOS/LuxLink-Mac-Bridge"
cp "$HERE/bridge.py" "$HERE/prepare-auto.py" "$APP/Contents/Resources/mac/"
if [ -f "$HERE/pairing.py" ]; then cp "$HERE/pairing.py" "$APP/Contents/Resources/mac/"; fi
cp "$HERE/../pair-on-mac.sh" "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>LuxLink Mac Bridge</string>
<key>CFBundleExecutable</key><string>LuxLink-Mac-Bridge</string>
<key>CFBundleIdentifier</key><string>com.local.LuxLink.MacBridge</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.3.0</string>
<key>CFBundleVersion</key><string>3</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSLocalNetworkUsageDescription</key><string>接收已配对 Windows 电脑请求，恢复这台 Mac 的外接屏。</string>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
