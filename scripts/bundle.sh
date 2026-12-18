#!/bin/sh
# Builds a release binary and wraps it in build/Redcar.app.
set -eu
cd "$(dirname "$0")/.."

swift build -c release
app="build/Redcar.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
bin="$(swift build -c release --show-bin-path)"
cp "$bin/Redcar" "$app/Contents/MacOS/Redcar"
# Bundle.module traps on launch unless SwiftPM's resource bundle (bundled
# triggers, the create-redcar-trigger skill) is in Contents/Resources.
# -R keeps the trigger scripts executable.
mkdir -p "$app/Contents/Resources"
cp -R "$bin/Redcar_Redcar.bundle" "$app/Contents/Resources/"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Redcar</string>
    <key>CFBundleExecutable</key><string>Redcar</string>
    <key>CFBundleIdentifier</key><string>dev.redcar.Redcar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "Built $app"
