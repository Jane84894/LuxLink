#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="LuxLink"
BUNDLE_ID="com.local.LuxLink"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
INSTALL_PATH="/Applications/$APP_NAME.app"
SIGN_IDENTITY="${LUXLINK_SIGN_IDENTITY:--}"

echo "==> [1/5] Generating Xcode project via xcodegen..."
if command -v xcodegen >/dev/null 2>&1; then
    (cd "$ROOT_DIR" && xcodegen generate --spec project.yml)
else
    echo "Warning: xcodegen not found; skipping .xcodeproj generation."
fi

build_with_command_line_tools() {
    local sdk_path file
    local swift_files=()
    sdk_path="$(xcrun --show-sdk-path)"
    mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
    while IFS= read -r -d '' file; do
        swift_files+=("$file")
    done < <(find "$ROOT_DIR/LuxLink/App" "$ROOT_DIR/LuxLink/Models" "$ROOT_DIR/LuxLink/Services" "$ROOT_DIR/LuxLink/Views" -name "*.swift" -print0)

    swiftc \
        -target arm64-apple-macosx26.0 \
        -sdk "$sdk_path" \
        -swift-version 5 \
        -O \
        -import-objc-header "$ROOT_DIR/LuxLink/Bridge/LuxLink-Bridging-Header.h" \
        -framework SwiftUI \
        -framework AppKit \
        -framework AppIntents \
        -framework Charts \
        -framework CoreGraphics \
        -framework CoreFoundation \
        -framework IOKit \
        -framework Carbon \
        -framework ServiceManagement \
        "${swift_files[@]}" \
        -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

    if [[ -f "$ROOT_DIR/LuxLink/App/AppIcon.icns" ]]; then
        cp "$ROOT_DIR/LuxLink/App/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
    fi
    for localization in "$ROOT_DIR"/LuxLink/Resources/*.lproj; do
        cp -R "$localization" "$APP_BUNDLE/Contents/Resources/"
    done
    sed -e "s|\$(EXECUTABLE_NAME)|$APP_NAME|g" \
        -e "s|\$(PRODUCT_BUNDLE_IDENTIFIER)|$BUNDLE_ID|g" \
        "$ROOT_DIR/LuxLink/App/Info.plist" > "$APP_BUNDLE/Contents/Info.plist"
}

echo "==> [2/5] Preparing $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"

echo "==> [3/5] Compiling Swift sources (arm64, macOS 26.0+, no sandbox)..."
if xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
    xcodebuild -project "$ROOT_DIR/LuxLink.xcodeproj" -target "$APP_NAME" -configuration Release \
        -sdk macosx ARCHS=arm64 CONFIGURATION_BUILD_DIR="$BUILD_DIR"
else
    echo "Building with Command Line Tools. In Shortcuts, use Run Shell Script with the LuxLink CLI."
    build_with_command_line_tools
fi

echo "==> [4/5] Checking Info.plist and signing..."
plutil -lint "$APP_BUNDLE/Contents/Info.plist"

codesign --force --deep --sign "$SIGN_IDENTITY" \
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
