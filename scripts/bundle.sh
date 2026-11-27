#!/bin/zsh
# Build Derust.app into ./build. Use --install to copy it to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/Derust.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Derust" "$APP/Contents/MacOS/Derust"
# Regenerate the icon with scripts/make-icon.swift if you change its design.
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Derust</string>
    <key>CFBundleDisplayName</key><string>Derust</string>
    <key>CFBundleIdentifier</key><string>app.derust.Derust</string>
    <key>CFBundleExecutable</key><string>Derust</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x Derust || true
    while pgrep -x Derust >/dev/null; do sleep 0.2; done
    rm -rf /Applications/Derust.app
    # Move, not copy: a second copy in ./build shows up as a duplicate in Spotlight.
    mv "$APP" /Applications/
    open /Applications/Derust.app
    echo "Installed /Applications/Derust.app"
fi
