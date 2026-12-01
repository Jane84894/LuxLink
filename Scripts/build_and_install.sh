#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="LuxLink"
BUNDLE_ID="com.local.LuxLink"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
INSTALL_PATH="/Applications/$APP_NAME.app"

echo "==> [1/5] Generating Xcode project via xcodegen..."
if command -v xcodegen >/dev/null 2>&1; then
    (cd "$ROOT_DIR" && xcodegen generate --spec project.yml)
else
    echo "Warning: xcodegen not found; skipping .xcodeproj generation."
fi

echo "==> [2/5] Preparing $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "==> [3/5] Compiling Swift sources (arm64, macOS 26.0+, no sandbox)..."
SDK_PATH="$(xcrun --show-sdk-path)"
SWIFT_FILES=()
while IFS= read -r -d '' file; do
    SWIFT_FILES+=("$file")
done < <(find "$ROOT_DIR/LuxLink/App" "$ROOT_DIR/LuxLink/Models" "$ROOT_DIR/LuxLink/Services" "$ROOT_DIR/LuxLink/Views" -name "*.swift" -print0)

swiftc \
    -target arm64-apple-macosx26.0 \
    -sdk "$SDK_PATH" \
    -swift-version 5 \
    -O \
    -import-objc-header "$ROOT_DIR/LuxLink/Bridge/LuxLink-Bridging-Header.h" \
    -framework SwiftUI \
    -framework AppKit \
    -framework Charts \
    -framework CoreGraphics \
    -framework CoreFoundation \
    -framework IOKit \
    -framework Carbon \
    -framework ServiceManagement \
    "${SWIFT_FILES[@]}" \
    -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "==> [4/5] Writing Info.plist, Resources & Code Signing..."
if [[ -f "$ROOT_DIR/LuxLink/App/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/LuxLink/App/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
for localization in "$ROOT_DIR"/LuxLink/Resources/*.lproj; do
    cp -R "$localization" "$APP_BUNDLE/Contents/Resources/"
done
sed -e "s|\$(EXECUTABLE_NAME)|$APP_NAME|g" \
    -e "s|\$(PRODUCT_BUNDLE_IDENTIFIER)|$BUNDLE_ID|g" \
    "$ROOT_DIR/LuxLink/App/Info.plist" > "$APP_BUNDLE/Contents/Info.plist"
plutil -lint "$APP_BUNDLE/Contents/Info.plist"

codesign --force --deep --sign - \
    --entitlements "$ROOT_DIR/LuxLink/App/LuxLink.entitlements" \
    "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

if [[ "${1:-}" == "--install" ]]; then
    echo "==> [5/5] Installing to $INSTALL_PATH..."
    pkill -x "$APP_NAME" >/dev/null 2>&1 || true
    sleep 0.4
    rm -rf "$INSTALL_PATH"
    ditto "$APP_BUNDLE" "$INSTALL_PATH"
    codesign --verify --deep --strict "$INSTALL_PATH"
    if [[ -d "/opt/homebrew/bin" && -w "/opt/homebrew/bin" ]]; then
        ln -sf "$INSTALL_PATH/Contents/MacOS/$APP_NAME" "/opt/homebrew/bin/luxlink"
        echo "✅ Installed CLI symlink: /opt/homebrew/bin/luxlink"
    fi
    echo "✅ Installed: $INSTALL_PATH"
else
    echo "==> [5/5] Build complete: $APP_BUNDLE (pass --install to install to /Applications)"
fi
