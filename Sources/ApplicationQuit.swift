import AppKit

@MainActor
enum ApplicationQuit {
    static func target(for pid: pid_t, in app: AppMemory) -> NSRunningApplication? {
        guard let expectedURL = app.bundleURL?.standardizedFileURL,
              expectedURL != Bundle.main.bundleURL.standardizedFileURL,
              !app.sessionProtectedPIDs.contains(pid),
              let target = NSRunningApplication(processIdentifier: pid),
              !target.isTerminated, target.activationPolicy == .regular,
              let targetURL = target.bundleURL?.standardizedFileURL,
              target.bundleIdentifier != "com.apple.finder",
              !MemorySampler.sessionBundleIdentifiers.contains(target.bundleIdentifier ?? "") else { return nil }
        if app.pids.contains(pid) { return targetURL == expectedURL ? target : nil }
        // A bundled GUI app can have its own documents and quit handling.
        return targetURL.path.hasPrefix(expectedURL.path + "/") ? target : nil
    }

    static func canRequest(_ app: AppMemory) -> Bool {
        app.pids.contains { target(for: $0, in: app) != nil }
    }

    static func request(_ app: AppMemory) async -> String {
        guard canRequest(app), let url = app.bundleURL?.standardizedFileURL else {
            return "That app is no longer available to quit."
        }
        let fresh = await Task.detached(priority: .userInitiated) {
            MemorySampler.currentApps().first { $0.bundleURL == url }
        }.value
        guard let fresh else { return "That app is no longer available to quit." }
        let running = app.pids.filter { fresh.pids.contains($0) }.compactMap { target(for: $0, in: fresh) }
        guard !running.isEmpty else { return "That app is no longer available to quit." }
        let sent = running.filter { $0.terminate() }.count
        guard sent > 0 else { return "The quit request could not be sent." }
        return sent == running.count
            ? "Quit requested. The app may ask you to save your work."
            : "Some quit requests could not be sent."
    }
}
