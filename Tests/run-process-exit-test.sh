#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.build/process-exit-tests"
fixture="$root/Sample Library.app"
mkdir -p "$root"
lock="$root/run.lock"
mkdir "$lock" || { echo "A fixture build or test is already in progress." >&2; exit 1; }
trap 'rm -rf "$lock"' EXIT
case "${1:-}" in ""|--build-only) ;; *) exit 2 ;; esac

# Never replace executables underneath a fixture opened earlier for manual QA.
check_stopped() {
    ps -axo comm= > "$lock/commands"
    if awk -v prefix="$fixture/Contents/" 'index($0,prefix)==1 {seen=1} END {exit !seen}' "$lock/commands"; then
        echo "Sample Library or one of its helpers is already running." >&2
        return 1
    fi
}
check_stopped
bundle="$lock/Sample Library.app"
mkdir -p "$bundle/Contents/"{MacOS,Helpers}
cat > "$lock/main.swift" <<'SWIFT'
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let helpers = ["Page Indexer", "Library Cache"].map { name in
    let child = Process()
    child.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + name)
    child.arguments = [String(getpid())]
    try! child.run()
    return child
}
app.run()
SWIFT
cat > "$lock/helper.c" <<'C'
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    pid_t parent = (pid_t)atoi(argv[1]);
    if (parent <= 1 || getppid() != parent) return 2;
    if (strstr(argv[0], "/Library Cache")) signal(SIGTERM, SIG_IGN);
    const size_t bytes = 32 * 1024 * 1024;
    volatile unsigned char *pages = malloc(bytes);
    if (!pages) return 1;
    for (size_t i = 0; i < bytes; i += (size_t)getpagesize()) pages[i] = 1;
    // Helpers also exit if the owning app crashes or is stopped by the test runner.
    while (getppid() == parent) usleep(100000);
    return 0;
}
C
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Sample Library</string>
<key>CFBundleIdentifier</key><string>dev.braudyp.memorymonitor.sample-library</string>
<key>CFBundleExecutable</key><string>Sample Library</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
swiftc -swift-version 6 "$lock/main.swift" -o "$bundle/Contents/MacOS/Sample Library"
cc -Wall -Wextra -Werror "$lock/helper.c" -o "$bundle/Contents/Helpers/Page Indexer"
cp "$bundle/Contents/Helpers/Page Indexer" "$bundle/Contents/Helpers/Library Cache"
codesign --force --sign - "$bundle" >/dev/null
check_stopped
if [[ -e "$fixture" ]]; then mv "$fixture" "$lock/previous.app"; fi
mv "$bundle" "$fixture"
if [[ "${1:-}" == --build-only ]]; then exit 0; fi
swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -parse-as-library \
    Sources/MemorySampler.swift Sources/ApplicationQuit.swift Sources/ProcessExit.swift \
    Tests/ProcessExitTests.swift -o "$lock/process-exit-tests"

python3 - "$fixture" "$lock/process-exit-tests" <<'PY'
import os
import signal
import subprocess
import sys
import time

bundle, runner = sys.argv[1:]
def interrupt(signum, frame):
    raise KeyboardInterrupt
signal.signal(signal.SIGTERM, interrupt)
signal.signal(signal.SIGHUP, interrupt)
with subprocess.Popen([bundle + "/Contents/MacOS/Sample Library"]) as app:
    try:
        env = dict(os.environ, SAMPLE_LIBRARY_BUNDLE=bundle, SAMPLE_LIBRARY_PID=str(app.pid))
        subprocess.run([runner], env=env, timeout=60, check=True)
    finally:
        # An unreaped direct child cannot have its PID reused.
        if app.poll() is None:
            app.terminate()
            try:
                app.wait(timeout=3)
            except subprocess.TimeoutExpired:
                app.kill()
                app.wait(timeout=3)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            commands = subprocess.check_output(["ps", "-axo", "comm="], text=True).splitlines()
            if not any(path.startswith(bundle + "/Contents/") for path in commands):
                break
            time.sleep(0.1)
        else:
            raise RuntimeError("Fixture still running after cleanup")
PY
