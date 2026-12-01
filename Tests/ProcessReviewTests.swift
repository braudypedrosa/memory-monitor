// Run from the project directory with bash:
// { cat Sources/{MemorySampler,ApplicationQuit,ProcessExit,ProcessReview}.swift Tests/ProcessReviewTests.swift; echo 'MainActor.assumeIsolated { ProcessReviewTests.runAll() }'; } | swift -
import Foundation

@MainActor
enum ProcessReviewTests {
    static func runAll() {
        typealias Row = MemorySampler.ProcessMemory
        func row(_ pid: pid_t, _ parent: pid_t, _ bytes: UInt64?, _ quiet: Double = 30) -> Row {
            Row(pid: pid, parentPID: parent, executablePath: "/Applications/Cedar.app/worker",
                footprint: bytes, quietSeconds: quiet)
        }
        func app(_ root: pid_t, _ rows: [Row]) -> AppMemory {
            AppMemory(id: String(root), name: "Cedar", bundleURL: nil,
                      bytes: rows.reduce(0) { $0 + ($1.footprint ?? 0) }, pids: [root], processes: rows)
        }
        let apps = [
            app(10, [row(10, 1, 200), row(11, 10, 40), row(12, 10, 82), row(13, 10, 50)]),
            app(20, [row(20, 1, 110), row(21, 20, 82), row(22, 20, 65)]),
            app(30, [row(30, 1, 90), row(31, 30, 70, 29.99), row(32, 30, 13)]),
            app(40, [row(40, 1, 60), row(41, 40, nil), row(42, 40, 0)]),
            app(50, [row(50, 1, 59)]),
            app(60, [row(60, 13, 58)])
        ]
        var resolved = [pid_t]()
        func resolve(_ process: Row, _ app: AppMemory) -> ProcessExit.Action {
            resolved.append(process.pid)
            if process.pid == 50 { return .unavailable }
            return app.pids.contains(process.pid) ? .quitApp : .exitProcess
        }
        func ranked(_ foreground: pid_t?) -> [pid_t] {
            resolved = []
            let result = ProcessReview.ranked(in: apps, foregroundPID: foreground, action: resolve)
            precondition(Set(resolved).count == resolved.count)
            precondition(Set(resolved).isDisjoint(with: [30, 31, 40, 41, 42, 60]))
            return result.map(\.process.pid)
        }
        precondition(ranked(11) == [20, 12, 21, 22, 32])
        precondition(Set(resolved).isDisjoint(with: [10, 11, 13]))
        precondition(ranked(90) == [10, 20, 12, 21, 22, 11, 32])
        for foreground in [nil, getpid(), 10] as [pid_t?] {
            let expected: [pid_t] = foreground == 10 ? [20, 12, 21, 22, 11, 32] : [12, 21, 22, 11, 32]
            precondition(ranked(foreground) == expected)
        }
        let systemURL = URL(fileURLWithPath: "/System/Library/CoreServices/Cedar.app")
        let system = AppMemory(id: "system", name: "Cedar", bundleURL: systemURL, bytes: 90,
                               pids: [70], processes: [row(71, 70, 90)])
        precondition(ProcessReview.ranked(in: [system], foregroundPID: 90).isEmpty)
        print("PASS: process review ranking and action eligibility")
    }
}
