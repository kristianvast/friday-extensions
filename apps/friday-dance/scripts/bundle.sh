#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="release"
SKIP_INSTALL="${FRIDAY_DANCE_SKIP_INSTALL:-0}"
for arg in "$@"; do
    case "$arg" in
        --debug) CONFIG="debug" ;;
        --release) CONFIG="release" ;;
        --no-install) SKIP_INSTALL=1 ;;
        *) echo "Unknown arg: $arg" >&2; exit 2 ;;
    esac
done

identity() {
    if [ -n "${FRIDAY_SIGN_IDENTITY:-}" ]; then echo "$FRIDAY_SIGN_IDENTITY"; return; fi
    local valid
    valid=$(security find-identity -v -p codesigning)
    for kind in "Developer ID Application" "Apple Development"; do
        if grep -q "\"$kind: " <<<"$valid"; then
            grep -o "\"$kind: [^\"]*\"" <<<"$valid" | head -1 | tr -d '"'
            return
        fi
    done
    echo "-"
}

IDENTITY="$(identity)"
TIMESTAMP="--timestamp=none"
[[ "$IDENTITY" == "Developer ID Application:"* ]] && TIMESTAMP="--timestamp"

echo "Building FridayDance ($CONFIG) and signing with $IDENTITY"
swift build -c "$CONFIG" --product FridayDance
BIN="$(swift build -c "$CONFIG" --show-bin-path)/FridayDance"

APP=".build/Friday Dance.app"
INSTALL="/Applications/Friday Dance.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FridayDance"

if [ -d "assets/yolo11n-pose.mlmodelc" ]; then
    cp -R "assets/yolo11n-pose.mlmodelc" "$APP/Contents/Resources/"
elif [ -d "assets/yolo11n-pose.mlpackage" ]; then
    xcrun coremlcompiler compile "assets/yolo11n-pose.mlpackage" "$APP/Contents/Resources"
fi

if [ -d "assets/avatars" ]; then
    mkdir -p "$APP/Contents/Resources/avatars"
    cp assets/avatars/*.usdz "$APP/Contents/Resources/avatars/"
fi
if [ -f "assets/JustDanceDancer.usdz" ]; then
    cp "assets/JustDanceDancer.usdz" "$APP/Contents/Resources/"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Friday Dance</string>
    <key>CFBundleDisplayName</key><string>Friday Dance</string>
    <key>CFBundleIdentifier</key><string>com.kristianvastveit.friday-dance</string>
    <key>CFBundleExecutable</key><string>FridayDance</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSCameraUsageDescription</key><string>Friday Dance uses your webcam locally on this Mac for real-time 3D pose tracking while you dance.</string>
    <key>CFBundleURLTypes</key>
    <array><dict>
        <key>CFBundleURLName</key><string>com.kristianvastveit.friday-dance.url</string>
        <key>CFBundleURLSchemes</key><array><string>friday-dance</string></array>
    </dict></array>
</dict>
</plist>
PLIST

codesign --force --options runtime "$TIMESTAMP" --entitlements scripts/FridayDance.entitlements \
    --sign "$IDENTITY" --identifier com.kristianvastveit.friday-dance "$APP"
codesign --verify --deep --strict "$APP"

if [ "$SKIP_INSTALL" = "1" ]; then
    echo "BUNDLED $APP"
    exit 0
fi

rm -rf "$INSTALL"
ditto "$APP" "$INSTALL"
codesign --verify --deep --strict "$INSTALL"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALL"
echo "INSTALLED $INSTALL"
