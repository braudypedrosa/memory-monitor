import AppKit
import Foundation

@main
@MainActor
struct ProcessExitTests {
    typealias Row = MemorySampler.ProcessMemory

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SAMPLE_LIBRARY_BUNDLE"], let value = env["SAMPLE_LIBRARY_PID"],
              let pid = pid_t(value), pid > 1 else { throw Failure("Missing fixture identity") }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let mainPath = url.appendingPathComponent("Contents/MacOS/Sample Library").path
        let indexPath = url.appendingPathComponent("Contents/Helpers/Page Indexer").path
        let cachePath = url.appendingPathComponent("Contents/Helpers/Library Cache").path
        guard let parent = MemorySampler.readProcess(pid), parent.executablePath == mainPath,
              parent.userID == geteuid(), parent.realUserID == getuid(),
              parent.startTime != nil else { throw Failure("Unexpected fixture root") }

        func currentApp() async -> AppMemory? {
            let apps = await Task.detached { MemorySampler.currentApps() }.value
            return apps.first { $0.bundleURL == url && $0.pids == [pid] }
        }
        var ready: AppMemory?
        for _ in 0..<50 {
            if let app = await currentApp(), let root = app.processes.first(where: { $0.pid == pid }),
               root.startTime == parent.startTime, app.processes.count == 3,
               [indexPath, cachePath].allSatisfy({ path in
                   app.processes.contains { $0.executablePath == path && $0.parentPID == pid &&
                       ($0.footprint ?? 0) >= 24 * 1024 * 1024 }
               }) {
                ready = app
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let app = ready, let index = app.processes.first(where: { $0.executablePath == indexPath }),
              let cache = app.processes.first(where: { $0.executablePath == cachePath }),
              let birth = index.startTime else { throw Failure("Fixture and both helpers did not register") }

        func verifyFixture(_ child: Row) throws {
            let matches = NSRunningApplication.runningApplications(
                withBundleIdentifier: "dev.braudyp.memorymonitor.sample-library"
            )
            guard matches.count == 1, matches[0].processIdentifier == pid, matches[0].bundleURL == url,
                  MemorySampler.readProcess(pid)?.startTime == parent.startTime,
                  let live = MemorySampler.readProcess(child.pid), live.startTime != nil,
                  live.startTime == child.startTime, live.parentPID == pid, live.userID == geteuid(),
                  live.realUserID == getuid(), live.executablePath == child.executablePath,
                  [indexPath, cachePath].contains(live.executablePath) else {
                throw Failure("Fixture ownership or identity changed")
            }
        }
        func rejected(_ result: ProcessExit.Outcome) -> Bool {
            switch result {
            case .unavailable, .denied, .unverified: true
            case .exited, .stillRunning: false
            }
        }
        try verifyFixture(index)
        try verifyFixture(cache)
        try check(ProcessExit.action(for: parent, in: app) == .quitApp, "Expected normal quit for root")
        try check(ProcessExit.action(for: index, in: app) == .exitProcess, "Expected eligible child")
        var sessionApp = app
        sessionApp.sessionProtectedPIDs.insert(index.pid)
        try check(ProcessExit.action(for: index, in: sessionApp) == .unavailable, "Session helper must be protected")
        try check(await ProcessExit.request(index, in: sessionApp) == .unavailable, "Session helper exit must be rejected")
        try verifyFixture(index)
        let otherUID = getuid() ^ 1
        let protectedCases: [(pid_t, String, uid_t, uid_t)] = [
            (1, indexPath, geteuid(), getuid()),
            (getpid(), indexPath, geteuid(), getuid()),
            (index.pid, indexPath, otherUID, getuid()),
            (index.pid, indexPath, geteuid(), otherUID),
            (index.pid, "/usr/libexec/example", geteuid(), getuid()),
            (index.pid, "/Library/SystemExtensions/Example.systemextension/Contents/MacOS/Example", geteuid(), getuid())
        ]
        for (target, path, uid, ruid) in protectedCases {
            let protected = Row(pid: target, parentPID: pid, executablePath: path,
                                footprint: 1, startTime: birth, userID: uid, realUserID: ruid)
            var policyApp = app
            policyApp.processes = [protected]
            try check(ProcessExit.action(for: protected, in: policyApp) == .unavailable, "Protected target eligible")
        }
        print("PASS: root routes to normal quit and protected targets are unavailable")

        let stale = Row(pid: index.pid, parentPID: pid, executablePath: indexPath, footprint: index.footprint,
                        startTime: birth ^ 1, userID: index.userID, realUserID: index.realUserID)
        var staleApp = app
        staleApp.processes = app.processes.map { $0.pid == index.pid ? stale : $0 }
        try verifyFixture(index)
        try check(rejected(await ProcessExit.request(stale, in: staleApp)), "Stale birth accepted")
        try verifyFixture(index)

        let otherURL = url.deletingLastPathComponent().appendingPathComponent("Other Library.app")
        let other = AppMemory(id: "bundle:" + otherURL.path, name: "Other Library", bundleURL: otherURL,
                              bytes: app.bytes, pids: [pid], processes: app.processes)
        try check(rejected(await ProcessExit.request(index, in: other)), "Mismatched owner accepted")
        try verifyFixture(index)
        print("PASS: stale birth and mismatched owner rejected, original child alive")

        try verifyFixture(cache)
        try check(await ProcessExit.request(cache, in: app) == .stillRunning, "TERM-ignoring helper should survive")
        try verifyFixture(cache)
        try verifyFixture(index)
        try check(await ProcessExit.request(index, in: app) == .exited, "Selected helper did not exit")
        for _ in 0..<30 {
            if let after = await currentApp(), MemorySampler.readProcess(index.pid) == nil,
               Set(after.processes.map(\.pid)) == Set([pid, cache.pid]),
               after.bytes == after.processes.compactMap(\.footprint).reduce(0, +),
               app.bytes > after.bytes, app.bytes - after.bytes >= 16 * 1024 * 1024 {
                try verifyFixture(cache)
                print("PASS: Page Indexer exited, Sample Library and Library Cache survived, footprint decreased by \(app.bytes - after.bytes) bytes")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure("Fresh attribution failed to show child exit and footprint release")
    }
}
