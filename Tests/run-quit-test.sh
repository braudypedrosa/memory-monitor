#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_root="$PWD/.build/quit-test"
fixture="$test_root/Sample Notes.app"
mkdir -p "$fixture/Contents/MacOS"
cat > "$test_root/Fixture.swift" <<'SWIFT'
import AppKit
let application = NSApplication.shared
application.setActivationPolicy(.regular)
application.run()
SWIFT
cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Sample Notes</string>
<key>CFBundleIdentifier</key><string>dev.braudyp.memorymonitor.sample-notes</string>
<key>CFBundleExecutable</key><string>Sample Notes</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
swiftc "$test_root/Fixture.swift" -o "$fixture/Contents/MacOS/Sample Notes"
swiftc -swift-version 5 -parse-as-library Sources/MemorySampler.swift Sources/ApplicationQuit.swift Tests/ApplicationQuitTests.swift -o "$test_root/quit-tests"
codesign --force --sign - "$fixture" >/dev/null 2>&1
open -g -n "$fixture"
cleanup() {
    local pid command
    while read -r pid command; do
        if [[ "$command" == "$fixture/Contents/MacOS/Sample Notes" ]]; then
            kill "$pid" 2>/dev/null || true
        fi
    done < <(ps -Ao pid=,comm=)
}
trap cleanup EXIT
SAMPLE_NOTES_BUNDLE="$fixture" "$test_root/quit-tests"
