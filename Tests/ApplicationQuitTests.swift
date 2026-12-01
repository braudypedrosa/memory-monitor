import AppKit
import Foundation

@main
struct ApplicationQuitTests {
    @MainActor static func main() {
        guard let path = ProcessInfo.processInfo.environment["SAMPLE_NOTES_BUNDLE"] else {
            fatalError("Missing disposable test app")
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var matching: [NSRunningApplication] = []
        for _ in 0..<50 {
            matching = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL == url }
            if matching.count == 1 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        guard matching.count == 1, let pid = matching.first?.processIdentifier else {
            fatalError("Disposable app did not launch uniquely")
        }
        let app = AppMemory(id: "sample-notes", name: "Sample Notes", bundleURL: url, bytes: 1, pids: [pid])
        for _ in 0..<50 {
            if ApplicationQuit.canRequest(app) { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        precondition(ApplicationQuit.canRequest(app), "Disposable app did not register")
        let mismatch = AppMemory(id: "mismatch", name: "Sample Notes", bundleURL: URL(fileURLWithPath: "/Applications/Other.app"), bytes: 1, pids: [pid])
        precondition(!ApplicationQuit.canRequest(mismatch), "Mismatched bundle must not be eligible")
        precondition(ApplicationQuit.request(mismatch) == "That app is no longer available to quit.")
        let stale = AppMemory(id: "stale", name: "Sample Notes", bundleURL: url, bytes: 1, pids: [-1])
        precondition(!ApplicationQuit.canRequest(stale), "Stale PID must not be eligible")
        let result = ApplicationQuit.request(app)
        precondition(result.hasPrefix("Quit requested"), "Failed to request a normal quit: \(result)")
        for _ in 0..<50 {
            if NSRunningApplication(processIdentifier: pid)?.isTerminated != false { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        precondition(NSRunningApplication(processIdentifier: pid)?.isTerminated != false, "Disposable app did not quit")
        print("PASS: mismatched and stale targets rejected; disposable app quit normally")
    }
}
