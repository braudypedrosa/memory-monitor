import Foundation

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #file, line: UInt = #line) {
    precondition(actual == expected, "Expected \(expected), got \(actual)", file: file, line: line)
}

enum MemorySamplerTests {
    static func testPhysicalBreakdownAvoidsDoubleCountingAndAccountsForReservedRAM() {
        var stats = vm_statistics64()
        stats.free_count = 100
        stats.speculative_count = 20
        stats.wire_count = 200
        stats.compressor_page_count = 100
        stats.external_page_count = 300
        stats.internal_page_count = 200
        stats.purgeable_count = 50

        let snapshot = MemorySampler.makeSnapshot(
            total: 1_000 * 4_096, pageSize: 4_096, statistics: stats,
            swapUsed: 123, pressure: .normal, apps: []
        )
        expectEqual(snapshot.free, 100 * 4_096)
        expectEqual(snapshot.cached, 330 * 4_096)
        expectEqual(snapshot.app, 150 * 4_096)
        expectEqual(snapshot.compressed, 100 * 4_096)
        expectEqual(snapshot.wired, 200 * 4_096)
        expectEqual(snapshot.other, 120 * 4_096)
        expectEqual(snapshot.used, 570 * 4_096)
        expectEqual(snapshot.used + snapshot.cached + snapshot.free, snapshot.total)
        expectEqual(snapshot.swapUsed, 123)
    }

    static func testInconsistentCountersAreBoundedToPhysicalRAM() {
        var stats = vm_statistics64()
        stats.free_count = 60
        stats.wire_count = 30
        stats.compressor_page_count = 20
        stats.external_page_count = 5
        stats.speculative_count = 10
        stats.internal_page_count = 3
        stats.purgeable_count = 6
        let snapshot = MemorySampler.makeSnapshot(
            total: 100, pageSize: 1, statistics: stats,
            swapUsed: 0, pressure: .unknown, apps: []
        )
        expectEqual(snapshot.free, 60)
        expectEqual(snapshot.wired, 30)
        expectEqual(snapshot.compressed, 10)
        expectEqual(snapshot.other, 0)
        expectEqual(snapshot.cached, 0)
        expectEqual(snapshot.app, 0)
        expectEqual(snapshot.used + snapshot.cached + snapshot.free, snapshot.total)
    }

    static func testPressureUsesDispatchFlagsOnly() {
        expectEqual(MemorySampler.pressure(forDispatchLevel: 1), .normal)
        expectEqual(MemorySampler.pressure(forDispatchLevel: 2), .warning)
        expectEqual(MemorySampler.pressure(forDispatchLevel: 4), .critical)
        expectEqual(MemorySampler.pressure(forDispatchLevel: 0), .unknown)
        expectEqual(MemorySampler.pressure(forDispatchLevel: 3), .unknown)
    }

    static func testProcessesAreAssignedOnceIncludingLaunchdHelpers() {
        let cedar = URL(fileURLWithPath: "/Applications/Cedar.app")
        let helper = cedar.appendingPathComponent("Contents/Frameworks/Cedar Helper.app")
        let birch = URL(fileURLWithPath: "/Applications/Birch.app")
        let apps = [
            MemorySampler.RunningApp(pid: 10, name: "Cedar", bundleURL: cedar),
            MemorySampler.RunningApp(pid: 40, name: "Cedar Helper", bundleURL: helper),
            MemorySampler.RunningApp(pid: 50, name: "Birch", bundleURL: birch),
            MemorySampler.RunningApp(pid: 60, name: "Cedar", bundleURL: cedar)
        ]
        let processes = [
            MemorySampler.ProcessMemory(pid: 10, parentPID: 1, executablePath: nil, footprint: 100),
            MemorySampler.ProcessMemory(pid: 20, parentPID: 10, executablePath: nil, footprint: 60),
            MemorySampler.ProcessMemory(pid: 20, parentPID: 10, executablePath: nil, footprint: 60),
            MemorySampler.ProcessMemory(pid: 21, parentPID: 20, executablePath: nil, footprint: 50),
            MemorySampler.ProcessMemory(pid: 30, parentPID: 1, executablePath: "/Applications/Cedar.app/Contents/XPCServices/Service", footprint: 40),
            MemorySampler.ProcessMemory(pid: 31, parentPID: 30, executablePath: "/usr/bin/worker", footprint: 10),
            MemorySampler.ProcessMemory(pid: 40, parentPID: 1, executablePath: nil, footprint: 20),
            MemorySampler.ProcessMemory(pid: 50, parentPID: 10, executablePath: nil, footprint: 180),
            MemorySampler.ProcessMemory(pid: 51, parentPID: 50, executablePath: nil, footprint: 5),
            MemorySampler.ProcessMemory(pid: 60, parentPID: 1, executablePath: nil, footprint: 15),
            MemorySampler.ProcessMemory(pid: 70, parentPID: 1, executablePath: "/Applications/Cedar.app2/Contents/Other", footprint: 1_000),
            MemorySampler.ProcessMemory(pid: 80, parentPID: 81, executablePath: nil, footprint: 1_000),
            MemorySampler.ProcessMemory(pid: 81, parentPID: 80, executablePath: nil, footprint: nil)
        ]

        let result = MemorySampler.aggregate(apps: apps, processes: processes)
        expectEqual(result.count, 2)
        expectEqual(result.map(\.name), ["Cedar", "Birch"])
        expectEqual(result.map(\.bytes), [295, 185])
        expectEqual(result[0].pids, [10, 60])
        expectEqual(result[1].pids, [50])
        expectEqual(result[0].processes.map(\.pid), [10, 20, 21, 30, 40, 60, 31])
        expectEqual(result[1].processes.map(\.pid), [50, 51])
        expectEqual(result[0].processes[3].name, "Service")
        expectEqual(Set(result.map(\.id)).count, result.count)
    }

    static func testSessionProtectionFollowsProcessesAcrossAppGroups() {
        let cedar = URL(fileURLWithPath: "/Applications/Cedar.app")
        let apps = [
            MemorySampler.RunningApp(pid: 10, name: "Cedar", bundleURL: cedar,
                                     bundleIdentifier: "com.openai.codex"),
            MemorySampler.RunningApp(pid: 20, name: "Birch", bundleURL: nil,
                                     bundleIdentifier: "com.anthropic.claudefordesktop"),
            MemorySampler.RunningApp(pid: 30, name: "Maple", bundleURL: nil,
                                     bundleIdentifier: "com.google.antigravity"),
            MemorySampler.RunningApp(pid: 40, name: "Studio", bundleURL: nil),
            MemorySampler.RunningApp(pid: 50, name: "Shelf", bundleURL: nil)
        ]
        func row(_ pid: pid_t, _ parent: pid_t, path: String? = nil, footprint: UInt64? = 10) -> MemorySampler.ProcessMemory {
            MemorySampler.ProcessMemory(pid: pid, parentPID: parent, executablePath: path, footprint: footprint)
        }
        let processes = [
            row(10, 1, footprint: nil), row(11, 10),
            row(12, 1, path: cedar.appendingPathComponent("Contents/Helpers/Indexer").path),
            row(13, 12), row(20, 1), row(21, 20), row(30, 1), row(31, 30),
            row(40, 1), row(41, 40), row(42, 41, path: "/usr/local/bin/claude"), row(43, 42),
            row(44, 41), row(45, 40, path: "/usr/local/bin/claude-tools"), row(50, 10), row(51, 50)
        ]
        let result = MemorySampler.aggregate(apps: apps, processes: processes)
        expectEqual(result.first { $0.name == "Cedar" }?.sessionProtectedPIDs, Set([10, 11, 12, 13]))
        expectEqual(result.first { $0.name == "Birch" }?.sessionProtectedPIDs, Set([20, 21]))
        expectEqual(result.first { $0.name == "Maple" }?.sessionProtectedPIDs, Set([30, 31]))
        expectEqual(result.first { $0.name == "Studio" }?.sessionProtectedPIDs, Set([40, 41, 42, 43]))
        expectEqual(result.first { $0.name == "Shelf" }?.sessionProtectedPIDs, Set<pid_t>())
    }

    static func testAppWithoutBundleUsesPIDAndSkipsUnreadableFootprints() {
        let apps = [MemorySampler.RunningApp(pid: 100, name: "Utility", bundleURL: nil)]
        let processes = [
            MemorySampler.ProcessMemory(pid: 100, parentPID: 1, executablePath: nil, footprint: 20),
            MemorySampler.ProcessMemory(pid: 101, parentPID: 100, executablePath: nil, footprint: nil),
            MemorySampler.ProcessMemory(pid: 102, parentPID: 101, executablePath: nil, footprint: 10)
        ]
        let result = MemorySampler.aggregate(apps: apps, processes: processes)
        expectEqual(result.count, 1)
        expectEqual(result.first?.id, "pid:100")
        expectEqual(result.first?.bytes, 30)
        expectEqual(result.first?.pids, [100])
        expectEqual(result.first?.processes.map(\.pid), [100, 102])
    }

    static func testFootprintTiesUseAscendingPID() {
        let app = MemorySampler.RunningApp(pid: 30, name: "Cedar", bundleURL: nil)
        let processes = [33, 32, 30, 31].map { pid in
            MemorySampler.ProcessMemory(pid: Int32(pid), parentPID: 30, executablePath: nil,
                                        footprint: pid == 32 ? 20 : 10, name: "worker")
        }
        let result = MemorySampler.aggregate(apps: [app], processes: processes)
        expectEqual(result.first?.processes.map(\.pid), [32, 30, 31, 33])
        expectEqual(result.first?.processes.first?.name, "worker")
    }

    static func testCPURequiresTwoRecentReadingsOfSameProcess() {
        func process(_ start: UInt64? = 8, pid: pid_t = 20, user: UInt64 = 100,
                     system: UInt64 = 80, at: UInt64 = 1_000) -> MemorySampler.ProcessMemory {
            .init(pid: pid, parentPID: 1, executablePath: nil, footprint: 1, startTime: start,
                  cpuReading: .init(userTicks: user, systemTicks: system, sampledAt: at))
        }
        let old = process()
        let current = process(user: 220, system: 110, at: 1_100)
        expectEqual(MemorySampler.cpuPercent(for: current, previous: old), 150)
        expectEqual(MemorySampler.cpuPercent(for: process(at: 1_100), previous: old), 0)
        let noCounters = MemorySampler.ProcessMemory(pid: 20, parentPID: 1, executablePath: nil,
                                                    footprint: nil, startTime: 8)
        for prior in [nil, process(7), process(nil), process(pid: 21), noCounters,
                      process(user: 221), process(system: 111), process(at: 1_100), process(at: 1_101)] {
            expectEqual(MemorySampler.cpuPercent(for: current, previous: prior), nil)
        }
        expectEqual(MemorySampler.cpuPercent(for: process(at: UInt64.max), previous: old), nil)
    }

    static func testContinuousQuietIntervals() {
        var scale = mach_timebase_info_data_t()
        precondition(mach_timebase_info(&scale) == KERN_SUCCESS)
        let second = 1_000_000_000 * UInt64(scale.denom) / UInt64(scale.numer)
        func sample(_ at: UInt64, pid: pid_t = 20, parent: pid_t = 2, birth: UInt64? = 5,
                    path: String? = "/Applications/Cedar", uid: uid_t? = 501,
                    realUID: uid_t? = 501, user: UInt64 = 100, system: UInt64 = 80,
                    read: UInt64? = 50, written: UInt64? = 40, wake: UInt64? = 0,
                    version: UInt32? = 1) -> MemorySampler.ProcessMemory {
            .init(pid: pid, parentPID: parent, executablePath: path, footprint: 100,
                  startTime: birth, userID: uid, realUserID: realUID,
                  cpuReading: .init(userTicks: user, systemTicks: system, sampledAt: at * second,
                                    diskBytesRead: read, diskBytesWritten: written,
                                    lastWake: wake, pidVersion: version))
        }
        let update = MemorySampler.updatingActivity
        let first = update(sample(1), nil)
        expectEqual(first.quietSeconds, 0)
        let next = update(sample(16), first)
        expectEqual(next.quietSeconds, 15)
        let ready = update(sample(31), next)
        expectEqual(ready.quietSeconds, 30)
        let below = update(sample(32, user: 100 + second / 1_000 - 1), ready)
        expectEqual(below.quietSeconds, 31)
        for invalid in [
            sample(32, user: 100 + second / 1_000), sample(32, read: 51), sample(32, written: 41),
            sample(32, read: 49), sample(32, written: 39), sample(32, user: 99), sample(32, system: 79),
            sample(32, read: nil), sample(32, written: nil), sample(47), sample(31), sample(30),
            sample(32, wake: 1), sample(32, wake: nil), sample(32, version: 2), sample(32, version: nil),
            sample(32, pid: 21), sample(32, parent: 3), sample(32, birth: 6), sample(32, birth: nil),
            sample(32, path: "/Applications/Birch"), sample(32, path: nil),
            sample(32, uid: nil), sample(32, uid: 502), sample(32, realUID: 502)
        ] {
            expectEqual(update(invalid, ready).quietSeconds, 0)
        }
        expectEqual(update(sample(32), nil).quietSeconds, 0)
        let noisy = update(sample(32, written: 41), ready)
        expectEqual(update(sample(35, written: 41), noisy).quietSeconds, 3)
    }

    static func testReadCurrentProcessIdentity() {
        guard let process = MemorySampler.readProcess(getpid()) else { preconditionFailure("Missing test process") }
        expectEqual(process.pid, getpid())
        expectEqual(process.parentPID, getppid())
        expectEqual(process.userID, geteuid())
        expectEqual(process.realUserID, getuid())
        precondition(process.startTime != nil && process.startTime == MemorySampler.readProcess(getpid())?.startTime)
        guard let path = process.executablePath else { preconditionFailure("Missing own executable path") }
        expectEqual(process.name, URL(fileURLWithPath: path).lastPathComponent)
        expectEqual(process.cpuPercent, nil)
        precondition(process.cpuReading?.diskBytesRead != nil && process.cpuReading?.diskBytesWritten != nil)
        precondition(process.cpuReading?.pidVersion != nil && process.cpuReading?.lastWake != nil)
        precondition(MemorySampler.readProcess(-1) == nil)
    }

    static func testLiveSampleOnBackgroundSerialQueue() {
        guard let snapshot = DispatchQueue(label: "memory-sampler-test").sync(execute: {
            MemorySampler().sample()
        }) else { preconditionFailure("Live sampling failed") }
        precondition(snapshot.total > 0)
        expectEqual(snapshot.used + snapshot.cached + snapshot.free, snapshot.total)
        expectEqual(Set(snapshot.apps.map(\.id)).count, snapshot.apps.count)
        precondition(snapshot.apps.allSatisfy { !$0.pids.isEmpty && $0.pids == Array(Set($0.pids)).sorted() })
        precondition(zip(snapshot.apps, snapshot.apps.dropFirst()).allSatisfy { $0.bytes >= $1.bytes })
    }

    static func testRepeatedSamplesReleaseHostPort() {
        func hostSendRights() -> mach_port_urefs_t {
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            var count: mach_port_urefs_t = 0
            let result = mach_port_get_refs(mach_task_self_, host, mach_port_right_t(MACH_PORT_RIGHT_SEND), &count)
            precondition(result == KERN_SUCCESS)
            return count
        }

        let sampler = MemorySampler()
        precondition(sampler.sample() != nil)
        let before = hostSendRights()
        for _ in 0..<8 { precondition(sampler.sample() != nil) }
        expectEqual(hostSendRights(), before)
    }

    static func runAll() {
        let tests: [(String, () -> Void)] = [
            ("physical breakdown", testPhysicalBreakdownAvoidsDoubleCountingAndAccountsForReservedRAM),
            ("bounded counters", testInconsistentCountersAreBoundedToPhysicalRAM),
            ("pressure flags", testPressureUsesDispatchFlagsOnly),
            ("process aggregation", testProcessesAreAssignedOnceIncludingLaunchdHelpers),
            ("session protection across process groups", testSessionProtectionFollowsProcessesAcrossAppGroups),
            ("missing bundle or footprint", testAppWithoutBundleUsesPIDAndSkipsUnreadableFootprints),
            ("footprint tie order", testFootprintTiesUseAscendingPID),
            ("CPU reading identity and interval", testCPURequiresTwoRecentReadingsOfSameProcess),
            ("continuous quiet intervals", testContinuousQuietIntervals),
            ("single process identity", testReadCurrentProcessIdentity),
            ("live background sample", testLiveSampleOnBackgroundSerialQueue),
            ("host port release", testRepeatedSamplesReleaseHostPort)
        ]
        for (name, test) in tests {
            test()
            print("PASS: \(name)")
        }
    }
}
