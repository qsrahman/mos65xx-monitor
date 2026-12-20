#!/bin/sh
# Builds "build/M6502 Monitor.app".
set -e
cd "$(dirname "$0")"
swift build -c release
app="build/M6502 Monitor.app"
# A binary copied over an old one keeps its cached signature, and macOS then kills it.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/Monitor" "$app/Contents/MacOS/Monitor"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Monitor</string>
  <key>CFBundleIdentifier</key><string>local.mos65xx.monitor</string>
  <key>CFBundleName</key><string>M6502 Monitor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array>
      <string>public.assembly-source</string><string>public.plain-text</string>
    </array>
  </dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "$app"
