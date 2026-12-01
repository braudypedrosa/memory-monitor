#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

xcrun swiftc -swift-version 6 -warnings-as-errors -parse-as-library -typecheck Sources/*.swift

run_suite() {
    local entry="$1"
    shift
    { cat "$@"; printf '\n%s\n' "$entry"; } | xcrun swift -
}

run_suite 'MemorySamplerTests.runAll()' Sources/MemorySampler.swift Tests/MemorySamplerTests.swift
run_suite 'TemperatureSamplerTests.runAll()' Sources/TemperatureSampler.swift Tests/TemperatureSamplerTests.swift
run_suite 'ChromeTabSamplerTests.runAll()' Sources/ChromeTabSampler.swift Tests/ChromeTabSamplerTests.swift
run_suite 'MainActor.assumeIsolated { ProcessReviewTests.runAll() }' \
    Sources/{MemorySampler,ApplicationQuit,ProcessExit,ProcessReview}.swift Tests/ProcessReviewTests.swift

./Tests/run-quit-test.sh
./Tests/run-process-exit-test.sh
