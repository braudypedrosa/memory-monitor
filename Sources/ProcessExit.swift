import AppKit
import Darwin

@MainActor
enum ProcessExit {
    enum Action { case quitApp, exitProcess, unavailable }
    enum Outcome { case exited, stillRunning, unavailable, denied, unverified }

    static func action(for process: MemorySampler.ProcessMemory, in app: AppMemory) -> Action {
        guard let owner = app.bundleURL?.standardizedFileURL,
              owner != Bundle.main.bundleURL.standardizedFileURL, !app.pids.contains(getpid()),
              !app.sessionProtectedPIDs.contains(process.pid),
              !owner.path.hasPrefix("/System/Library/"),
              Bundle(url: owner)?.bundleIdentifier != "com.cloudflare.1dot1dot1dot1.macos",
              process.pid > 1, process.pid != getpid(), process.startTime != nil,
              getuid() != 0, process.userID == geteuid(), process.realUserID == getuid(),
              let path = process.executablePath else { return .unavailable }
        if app.pids.contains(process.pid) || NSRunningApplication(processIdentifier: process.pid)?.activationPolicy == .regular {
            return ApplicationQuit.target(for: process.pid, in: app) == nil ? .unavailable : .quitApp
        }
        // System services and network extensions can also appear within an app's group.
        guard !path.hasPrefix("/System/Library/"), !path.hasPrefix("/usr/libexec/"),
              !path.hasPrefix("/sbin/"), !path.hasPrefix("/usr/sbin/"),
              !path.hasPrefix("/Library/SystemExtensions/"), !path.contains(".systemextension/")
        else { return .unavailable }
        return .exitProcess
    }

    static func request(_ selected: MemorySampler.ProcessMemory, in app: AppMemory) async -> Outcome {
        let expected = action(for: selected, in: app)
        guard expected != .unavailable else { return .unavailable }
        let freshApp = await Task.detached(priority: .userInitiated) {
            MemorySampler.currentApps().first { $0.id == app.id }
        }.value
        guard let freshApp, freshApp.bundleURL == app.bundleURL, sharesRunningRoot(app, freshApp),
              let current = freshApp.processes.first(where: { $0.pid == selected.pid }),
              matches(current, selected), action(for: current, in: freshApp) == expected
        else { return .unavailable }

        // Subscribe before sending so even an immediate exit is observable.
        let queue = kqueue()
        defer { if queue >= 0 { close(queue) } }
        var event = kevent(ident: UInt(selected.pid), filter: Int16(EVFILT_PROC),
                           flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        let observing = queue >= 0 && kevent(queue, &event, 1, nil, 0, nil) == 0
        switch expected {
        case .quitApp:
            guard let target = ApplicationQuit.target(for: selected.pid, in: freshApp),
                  let latest = MemorySampler.readProcess(selected.pid), matches(latest, selected)
            else { return .unavailable }
            guard target.terminate() else { return .denied }
        case .exitProcess:
            guard var token = MemorySampler.auditToken(for: selected.pid) else { return .denied }
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath_audittoken(&token, &path, UInt32(path.count)) > 0,
                  String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == selected.executablePath,
                  let latest = MemorySampler.readProcess(selected.pid), matches(latest, selected),
                  action(for: latest, in: freshApp) == .exitProcess
            else { return .unavailable }
            // The kernel checks the process generation again when delivering this signal.
            let sent = proc_signal_with_audittoken(&token, SIGTERM)
            if sent != 0 { return (sent < 0 ? errno : sent) == ESRCH ? .unavailable : .denied }
        case .unavailable:
            return .unavailable
        }

        guard observing else { return .unverified }
        return await Task.detached(priority: .utility) {
            var received = kevent()
            var timeout = timespec(tv_sec: 5, tv_nsec: 0)
            let count = kevent(queue, nil, 0, &received, 1, &timeout)
            if count == 0 { return Outcome.stillRunning }
            guard count == 1, received.ident == UInt(selected.pid),
                  received.flags & UInt16(EV_ERROR) == 0, received.fflags & UInt32(NOTE_EXIT) != 0
            else { return Outcome.unverified }
            return Outcome.exited
        }.value
    }

    private static func matches(_ current: MemorySampler.ProcessMemory, _ selected: MemorySampler.ProcessMemory) -> Bool {
        current.pid == selected.pid && current.startTime != nil && current.startTime == selected.startTime &&
        (selected.cpuReading?.pidVersion == nil || current.cpuReading?.pidVersion == selected.cpuReading?.pidVersion) &&
        current.executablePath == selected.executablePath && current.parentPID == selected.parentPID &&
        current.userID == selected.userID && current.realUserID == selected.realUserID
    }

    private static func sharesRunningRoot(_ original: AppMemory, _ current: AppMemory) -> Bool {
        original.pids.contains { pid in
            guard current.pids.contains(pid),
                  let birth = original.processes.first(where: { $0.pid == pid })?.startTime else { return false }
            return current.processes.contains { $0.pid == pid && $0.startTime == birth }
        }
    }
}
