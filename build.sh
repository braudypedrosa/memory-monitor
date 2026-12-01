#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="$PWD/dist/Memory Monitor.app"
# Keep the app identity stable so Accessibility access survives local updates.
signer="${MEMORY_MONITOR_SIGN_IDENTITY:-}"
if [[ -z "$signer" ]]; then
    identities="$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}')"
    if [[ -z "$identities" || "$identities" == *$'\n'* ]]; then
        echo "Set MEMORY_MONITOR_SIGN_IDENTITY to your Apple Development signing identity." >&2
        exit 1
    fi
    signer="$identities"
fi
if [[ "$signer" == "-" ]]; then
    echo "Memory Monitor needs a certificate-backed signing identity for Accessibility." >&2
    exit 1
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Icons"
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 Sources/*.swift -o "$app/Contents/MacOS/Memory Monitor"
cp Resources/Icons/memory-stick.svg Resources/Icons/LICENSE.md "$app/Contents/Resources/Icons/"
cp Resources/Icons/MemoryMonitor.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Memory Monitor</string>
<key>CFBundleDisplayName</key><string>Memory Monitor</string>
<key>CFBundleIdentifier</key><string>dev.braudyp.memorymonitor</string>
<key>CFBundleExecutable</key><string>Memory Monitor</string>
<key>CFBundleIconFile</key><string>MemoryMonitor.icns</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign "$signer" "$app"
codesign --verify --deep --strict "$app"
printf 'Built %s\n' "$app"
