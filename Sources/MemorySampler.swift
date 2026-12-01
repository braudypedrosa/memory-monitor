import AppKit
import Darwin
import Foundation

enum MemoryPressure: String {
    case normal, warning, critical, unknown
}

struct AppMemory: Identifiable {
    let id: String
    let name: String
    let bundleURL: URL?
    let bytes: UInt64
    let pids: [pid_t]
    var processes: [MemorySampler.ProcessMemory] = []
    var sessionProtectedPIDs: Set<pid_t> = []
}

struct MemorySnapshot {
    let total: UInt64
    let app: UInt64
    let wired: UInt64
    let compressed: UInt64
    let other: UInt64
    let cached: UInt64
    let free: UInt64
    let swapUsed: UInt64
    let pressure: MemoryPressure
    let apps: [AppMemory]

    // Other is installed RAM not accounted for by the sampled VM counters.
    var used: UInt64 { app + wired + compressed + other }
}

final class MemorySampler: Sendable {
    static let sessionBundleIdentifiers: Set<String> = [
        "com.openai.codex", "com.openai.sky.CUAService",
        "com.anthropic.claudefordesktop", "com.anthropic.claude-code",
        "com.google.antigravity"
    ]

    struct RunningApp {
        let pid: pid_t
        let name: String
        let bundleURL: URL?
        var bundleIdentifier: String? = nil
    }

    struct ProcessMemory {
        let pid: pid_t
        let parentPID: pid_t
        let executablePath: String?
        let footprint: UInt64?
        let startTime: UInt64?
        let userID: uid_t?
        let realUserID: uid_t?
        let name: String
        var cpuPercent: Double?
        var quietSeconds: TimeInterval
        let cpuReading: CPUReading?

        init(pid: pid_t, parentPID: pid_t, executablePath: String?, footprint: UInt64?,
             startTime: UInt64? = nil, userID: uid_t? = nil, realUserID: uid_t? = nil,
             name: String = "", cpuPercent: Double? = nil, cpuReading: CPUReading? = nil,
             quietSeconds: TimeInterval = 0) {
            self.pid = pid
            self.parentPID = parentPID
            self.executablePath = executablePath
            self.footprint = footprint
            self.startTime = startTime
            self.userID = userID
            self.realUserID = realUserID
            self.name = executablePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? name
            self.cpuPercent = cpuPercent
            self.quietSeconds = quietSeconds
            self.cpuReading = cpuReading
        }
    }

    struct CPUReading {
        let userTicks: UInt64
        let systemTicks: UInt64
        let sampledAt: UInt64
        var diskBytesRead: UInt64?
        var diskBytesWritten: UInt64?
        var lastWake: UInt64?
        var pidVersion: UInt32?
    }

    func sample(previous: MemorySnapshot? = nil) -> MemorySnapshot? {
        let total = ProcessInfo.processInfo.physicalMemory
        guard total > 0 else { return nil }

        var statistics = vm_statistics64()
        let capacity = MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let host = mach_host_self()
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        mach_port_deallocate(mach_task_self_, host)
        guard result == KERN_SUCCESS else { return nil }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0,
              swapSize == MemoryLayout<xsw_usage>.size else { return nil }

        return Self.makeSnapshot(
            total: total,
            pageSize: UInt64(getpagesize()),
            statistics: statistics,
            swapUsed: swap.xsu_used,
            pressure: Self.readPressure(),
            apps: Self.currentApps(previous: previous)
        )
    }

    static func currentApps() -> [AppMemory] {
        currentApps(previous: nil)
    }

    private static func currentApps(previous: MemorySnapshot?) -> [AppMemory] {
        let apps = NSWorkspace.shared.runningApplications.compactMap { application -> RunningApp? in
            guard !application.isTerminated, application.processIdentifier > 0,
                  application.activationPolicy == .regular || application.activationPolicy == .accessory
            else { return nil }
            let url = application.bundleURL?.standardizedFileURL
            let name = application.localizedName ?? url?.deletingPathExtension().lastPathComponent ?? "Application"
            return RunningApp(pid: application.processIdentifier, name: name, bundleURL: url,
                              bundleIdentifier: application.bundleIdentifier)
        }
        let prior = (previous?.apps ?? []).flatMap(\.processes)
        let byPID = Dictionary(prior.map { ($0.pid, $0) }, uniquingKeysWith: { _, last in last })
        let wake = lastWake()
        let readings = readProcesses(lastWake: wake)
        let sameWake = wake == lastWake()
        let processes = readings.map { process in
            updatingActivity(for: process, previous: sameWake ? byPID[process.pid] : nil)
        }
        return aggregate(apps: apps, processes: processes)
    }

    static func cpuPercent(for process: ProcessMemory, previous: ProcessMemory?) -> Double? {
        updatingActivity(for: process, previous: previous).cpuPercent
    }

    static func updatingActivity(for sample: ProcessMemory, previous: ProcessMemory?) -> ProcessMemory {
        var process = sample
        process.cpuPercent = nil
        process.quietSeconds = 0
        guard let previous, process.pid == previous.pid,
              let start = process.startTime, start == previous.startTime,
              let current = process.cpuReading, let old = previous.cpuReading,
              current.sampledAt > old.sampledAt,
              current.userTicks >= old.userTicks, current.systemTicks >= old.systemTicks else { return process }
        let intervalTicks = Double(current.sampledAt - old.sampledAt)
        var scale = mach_timebase_info_data_t()
        guard mach_timebase_info(&scale) == KERN_SUCCESS, scale.denom > 0 else { return process }
        let intervalNS = intervalTicks * Double(scale.numer) / Double(scale.denom)
        guard intervalNS <= 15_000_000_000 else { return process }
        // rusage CPU and mach_continuous_time use the same Mach tick scale.
        let busyTicks = Double(current.userTicks - old.userTicks) + Double(current.systemTicks - old.systemTicks)
        let percent = 100 * busyTicks / intervalTicks
        process.cpuPercent = percent
        if percent < 0.1, start > 0, process.pid > 0, process.parentPID > 0,
           process.parentPID == previous.parentPID,
           let path = process.executablePath, !path.isEmpty, path == previous.executablePath,
           let uid = process.userID, uid == previous.userID,
           let realUID = process.realUserID, realUID == previous.realUserID,
           let version = current.pidVersion, version == old.pidVersion,
           let wake = current.lastWake, wake == old.lastWake,
           let read = current.diskBytesRead, read == old.diskBytesRead,
           let written = current.diskBytesWritten, written == old.diskBytesWritten {
            process.quietSeconds = previous.quietSeconds + intervalNS / 1_000_000_000
        }
        return process
    }

    // VM counters are not an exhaustive partition of installed RAM. Preserve
    // the unaccounted remainder separately instead of treating it as wired.
    static func makeSnapshot(
        total: UInt64,
        pageSize: UInt64,
        statistics: vm_statistics64,
        swapUsed: UInt64,
        pressure: MemoryPressure,
        apps: [AppMemory]
    ) -> MemorySnapshot {
        var remaining = total
        func take(_ pages: UInt64) -> UInt64 {
            let (bytes, overflow) = pages.multipliedReportingOverflow(by: pageSize)
            let amount = min(remaining, overflow ? UInt64.max : bytes)
            remaining -= amount
            return amount
        }

        let free = take(UInt64(statistics.free_count))
        let measuredWired = take(UInt64(statistics.wire_count))
        let compressed = take(UInt64(statistics.compressor_page_count))
        let internalPages = UInt64(statistics.internal_page_count)
        let purgeable = min(internalPages, UInt64(statistics.purgeable_count))
        let externalPages = UInt64(statistics.external_page_count)
        // Speculative pages are already included in free_count.
        let cached = take(externalPages - min(externalPages, UInt64(statistics.speculative_count)) + purgeable)
        // This is system-wide anonymous pageable memory, not the sum of app footprints.
        let app = take(internalPages - purgeable)
        return MemorySnapshot(
            total: total, app: app, wired: measuredWired, compressed: compressed,
            other: remaining, cached: cached, free: free, swapUsed: swapUsed, pressure: pressure, apps: apps
        )
    }

    static func pressure(forDispatchLevel level: Int32) -> MemoryPressure {
        switch level {
        case Int32(DispatchSource.MemoryPressureEvent.normal.rawValue): return .normal
        case Int32(DispatchSource.MemoryPressureEvent.warning.rawValue): return .warning
        case Int32(DispatchSource.MemoryPressureEvent.critical.rawValue): return .critical
        default: return .unknown
        }
    }

    private static func readPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0,
              size == MemoryLayout<Int32>.size else { return .unknown }
        return pressure(forDispatchLevel: level)
    }

    private static func readProcesses(lastWake: UInt64?) -> [ProcessMemory] {
        var capacity = max(Int(proc_listallpids(nil, 0)) + 128, 256)
        var pids: [pid_t] = []
        for _ in 0..<3 {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let count = buffer.withUnsafeMutableBufferPointer {
                proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
            }
            guard count > 0 else { return [] }
            pids = Array(buffer.prefix(Int(count))).filter { $0 > 0 }
            if count < capacity { break }
            capacity *= 2
        }

        return pids.compactMap { readProcess($0, lastWake: lastWake) }
    }

    static func readProcess(_ pid: pid_t) -> ProcessMemory? {
        readProcess(pid, lastWake: lastWake())
    }

    // A short sleep can fall entirely inside the 15-second sampling window.
    private static func lastWake() -> UInt64? {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.waketime", &time, &size, nil, 0) == 0,
              size == MemoryLayout<timeval>.size else { return nil }
        return UInt64(time.tv_sec) * 1_000_000 + UInt64(time.tv_usec)
    }

    private static func readProcess(_ pid: pid_t, lastWake: UInt64?) -> ProcessMemory? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let infoSize = MemoryLayout<proc_bsdinfo>.size
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(infoSize)) == infoSize else { return nil }

        // The audit token distinguishes a new exec even at the same path.
        var token = info.pbi_uid == geteuid() ? auditToken(for: pid) : nil
        var usage = rusage_info_v2()
        let usageResult = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }

        let sampledAt = mach_continuous_time()
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var pathLength: Int32 = 0
        if var identity = token {
            pathLength = proc_pidpath_audittoken(&identity, &path, UInt32(path.count))
            if pathLength <= 0 { token = nil }
        }
        if pathLength <= 0 { pathLength = proc_pidpath(pid, &path, UInt32(path.count)) }
        let executablePath: String? = pathLength > 0
            ? String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            : nil
        // Bracket the separate path and rusage queries with BSD birth identity.
        var latest = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &latest, Int32(infoSize)) == infoSize,
              latest.pbi_pid == UInt32(pid), latest.pbi_start_tvsec == info.pbi_start_tvsec,
              latest.pbi_start_tvusec == info.pbi_start_tvusec else { return nil }
        let kernelName = withUnsafeBytes(of: latest.pbi_comm) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return ProcessMemory(
            pid: pid, parentPID: pid_t(latest.pbi_ppid), executablePath: executablePath,
            footprint: usageResult == 0 ? usage.ri_phys_footprint : nil,
            startTime: usageResult == 0 && usage.ri_proc_start_abstime != 0 ? usage.ri_proc_start_abstime : nil,
            userID: latest.pbi_uid, realUserID: latest.pbi_ruid, name: kernelName,
            cpuReading: usageResult == 0 ? CPUReading(
                userTicks: usage.ri_user_time, systemTicks: usage.ri_system_time, sampledAt: sampledAt,
                diskBytesRead: usage.ri_diskio_bytesread, diskBytesWritten: usage.ri_diskio_byteswritten,
                lastWake: lastWake, pidVersion: token?.val.7
            ) : nil
        )
    }

    static func auditToken(for pid: pid_t) -> audit_token_t? {
        var port: mach_port_name_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        let capacity = MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return result == KERN_SUCCESS && count == capacity ? token : nil
    }

    private static func sessionProtectedPIDs(apps: [RunningApp], processes: [pid_t: ProcessMemory]) -> Set<pid_t> {
        let sessionApps = apps.filter { sessionBundleIdentifiers.contains($0.bundleIdentifier ?? "") }
        let bundlePaths = sessionApps.compactMap { $0.bundleURL?.standardizedFileURL.path }
        let sessionExecutables: Set<String> = ["antigravity", "claude", "codex"]
        var roots = Set(sessionApps.map(\.pid))
        for process in processes.values {
            if sessionExecutables.contains(process.name.lowercased()) ||
                process.executablePath.map({ path in bundlePaths.contains { path.hasPrefix($0 + "/") } }) == true {
                roots.insert(process.pid)
            }
        }
        guard !roots.isEmpty else { return [] }

        // An independent app may have been opened from inside a session.
        let otherAppRoots = Set(apps.map(\.pid)).subtracting(roots)
        let children = Dictionary(grouping: processes.values, by: \.parentPID)
        var protected = roots
        var pending = Array(roots)
        while let pid = pending.popLast() {
            for child in children[pid] ?? [] {
                guard !otherAppRoots.contains(child.pid), protected.insert(child.pid).inserted else { continue }
                pending.append(child.pid)
            }
        }
        // A host can close its session. Protect the host without protecting its other branches.
        for root in roots {
            var parent = processes[root]?.parentPID
            while let pid = parent, pid > 1, protected.insert(pid).inserted {
                parent = processes[pid]?.parentPID
            }
        }
        return protected
    }

    // A PID is assigned once: to the nearest running app ancestor, or, when
    // launchd owns the process, to the containing running app bundle.
    static func aggregate(apps: [RunningApp], processes: [ProcessMemory]) -> [AppMemory] {
        let orderedApps = apps.sorted {
            let left = $0.bundleURL?.standardizedFileURL.path.count ?? Int.max
            let right = $1.bundleURL?.standardizedFileURL.path.count ?? Int.max
            return left == right ? $0.pid < $1.pid : left < right
        }
        var roots: [pid_t: String] = [:]
        var metadata: [String: RunningApp] = [:]
        var appPIDs: [String: Set<pid_t>] = [:]
        var bundleOwners: [(path: String, id: String)] = []

        for app in orderedApps {
            let path = app.bundleURL?.standardizedFileURL.path
            let enclosing = path.flatMap { path in
                bundleOwners.first { path == $0.path || path.hasPrefix($0.path + "/") }
            }
            let id = enclosing?.id ?? path.map { "bundle:\($0)" } ?? "pid:\(app.pid)"
            roots[app.pid] = id
            if metadata[id] == nil { metadata[id] = app }
            // Nested helper bundles contribute memory but are not separate quit targets.
            if enclosing == nil || path == enclosing?.path {
                appPIDs[id, default: []].insert(app.pid)
            }
            if let path, enclosing == nil { bundleOwners.append((path: path, id: id)) }
        }

        var byPID: [pid_t: ProcessMemory] = [:]
        for process in processes { byPID[process.pid] = process }
        let protectedPIDs = sessionProtectedPIDs(apps: apps, processes: byPID)
        var members: [String: [ProcessMemory]] = [:]

        for process in byPID.values {
            guard process.footprint != nil else { continue }
            var cursor = process.pid
            var seen = Set<pid_t>()
            var bundleOwner: String?
            var owner: String?
            while cursor > 0, seen.insert(cursor).inserted {
                if let root = roots[cursor] {
                    owner = root
                    break
                }
                guard let current = byPID[cursor] else { break }
                if bundleOwner == nil, let path = current.executablePath {
                    bundleOwner = bundleOwners.first { path.hasPrefix($0.path + "/") }?.id
                }
                cursor = current.parentPID
            }
            if let id = owner ?? bundleOwner { members[id, default: []].append(process) }
        }

        return members.compactMap { id, processes in
            guard let app = metadata[id] else { return nil }
            let pids = (appPIDs[id] ?? []).sorted()
            return AppMemory(
                id: id, name: app.name, bundleURL: app.bundleURL,
                bytes: processes.reduce(0) { $0 + ($1.footprint ?? 0) },
                pids: pids,
                processes: processes.sorted {
                    if $0.footprint == $1.footprint { return $0.pid < $1.pid }
                    return ($0.footprint ?? 0) > ($1.footprint ?? 0)
                },
                sessionProtectedPIDs: protectedPIDs.intersection(pids + processes.map(\.pid))
            )
        }.sorted {
            $0.bytes == $1.bytes ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.bytes > $1.bytes
        }
    }
}
