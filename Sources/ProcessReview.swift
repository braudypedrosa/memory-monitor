import Foundation

@MainActor
enum ProcessReview {
    static let topAppCount = 5

    struct Candidate {
        let app: AppMemory
        let process: MemorySampler.ProcessMemory
        let action: ProcessExit.Action
    }

    static func ranked(in apps: [AppMemory], foregroundPID: pid_t?) -> [Candidate] {
        ranked(in: apps, foregroundPID: foregroundPID, action: ProcessExit.action)
    }

    static func ranked(in apps: [AppMemory], foregroundPID: pid_t?,
                       action: (MemorySampler.ProcessMemory, AppMemory) -> ProcessExit.Action) -> [Candidate] {
        var parents = Set<pid_t>()
        for app in apps {
            for process in app.processes { parents.insert(process.parentPID) }
        }

        func qualifies(_ process: MemorySampler.ProcessMemory) -> Bool {
            (process.footprint ?? 0) > 0 && process.quietSeconds >= 30
        }

        var candidates: [Candidate] = []
        for app in apps.prefix(topAppCount) {
            let canQuit = foregroundPID != nil && foregroundPID != getpid() &&
                !app.pids.contains { $0 == foregroundPID } &&
                app.processes.allSatisfy { $0.pid != foregroundPID && qualifies($0) }
            for process in app.processes where process.pid != foregroundPID && qualifies(process) {
                let canExit = !parents.contains(process.pid) && !app.pids.contains(process.pid)
                guard canExit || canQuit else { continue }
                let resolved = action(process, app)
                guard (resolved == .exitProcess && canExit) || (resolved == .quitApp && canQuit) else { continue }
                candidates.append(Candidate(app: app, process: process, action: resolved))
            }
        }
        return candidates.sorted {
            if $0.process.footprint == $1.process.footprint { return $0.process.pid < $1.process.pid }
            return ($0.process.footprint ?? 0) > ($1.process.footprint ?? 0)
        }
    }
}
