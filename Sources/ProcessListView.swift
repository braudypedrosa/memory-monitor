import AppKit
import SwiftUI

struct ProcessListView: View {
    enum Scope: Hashable {
        case topApps
        case app(String)
    }

    @ObservedObject var model: MemoryModel
    let scope: Scope
    let selectScope: (Scope?) -> Void

    private struct Selection {
        let app: AppMemory
        let process: MemorySampler.ProcessMemory
        let action: ProcessExit.Action
    }

    @State private var search = ""
    @State private var pending: Selection?
    @State private var requesting = false
    @State private var status: String?
    @State private var candidates: [ProcessReview.Candidate] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(scope == .topApps ? "Processes to review" : "Processes")
                    .font(.system(size: 19, weight: .semibold))
                Spacer()
                Button("Back to Memory") { selectScope(nil) }
                    .controlSize(.small)
                    .disabled(requesting)
            }
            Divider().padding(.vertical, 13)
            if let pending {
                confirmation(pending)
            } else {
                processList
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 15)
        .frame(width: 390, height: 660, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(model.$snapshot) { snapshot in
            guard scope == .topApps else { return }
            let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
            candidates = ProcessReview.ranked(in: snapshot?.apps ?? [], foregroundPID: foreground == getpid() ? nil : foreground)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didCloseNotification)) { _ in
            pending = nil
        }
    }

    private var processList: some View {
        let apps = model.snapshot?.apps ?? []
        let app = apps.first { scope == .app($0.id) }
        let isTop = scope == .topApps
        let scopeName = isTop ? "Top apps" : (app?.name ?? "Choose an app")
        let searchLabel = isTop ? "Search by app, process name or PID" : "Search by process name or PID"
        let rows: [(app: AppMemory, process: MemorySampler.ProcessMemory)]
        if isTop {
            rows = model.unavailable ? [] : candidates.map { ($0.app, $0.process) }
        } else if let app {
            rows = app.processes.map { (app, $0) }
        } else {
            rows = []
        }
        return VStack(alignment: .leading, spacing: 8) {
            Menu {
                Button("Top apps") { selectScope(.topApps) }
                Divider()
                ForEach(apps) { option in
                    Button("\(option.name) (\(MemoryFormat.bytes(option.bytes)))") { selectScope(.app(option.id)) }
                }
            } label: {
                Text(scopeName).lineLimit(1)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Choose application, \(scopeName)")
            .disabled(requesting)

            if isTop || app != nil {
                if isTop {
                    Text("Largest footprints across the top \(min(apps.count, ProcessReview.topAppCount)) apps. Below 0.1% CPU with no recorded disk I/O for at least 30 seconds.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let app {
                    Text("\(app.processes.count) measured process\(app.processes.count == 1 ? "" : "es") · \(MemoryFormat.bytes(app.bytes)) total footprint")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                TextField(searchLabel, text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(searchLabel)
                    .padding(.vertical, 3)
                let matches = rows.filter { row in
                    search.isEmpty || row.process.name.localizedCaseInsensitiveContains(search) ||
                    String(row.process.pid).contains(search) || (isTop && row.app.name.localizedCaseInsensitiveContains(search))
                }
                if matches.isEmpty {
                    let emptyMessage = model.unavailable ? "A fresh reading is unavailable." : "No processes meet these criteria yet."
                    Text(isTop && search.isEmpty ? emptyMessage : "No matching processes.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack {
                        Text("Process")
                        Spacer()
                        Text("Footprint").padding(.trailing, 60)
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(matches, id: \.process.pid) { row in
                                processRow(row.process, app: row.app)
                                Divider()
                            }
                        }
                    }
                }
            } else {
                Text("This app is no longer in the current reading. Choose another app above.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Divider()
            if let status {
                Text(status).font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(isTop ? "A quiet process can still be waiting for work. Its app may restart it after exit." :
                 (model.unavailable ? "Update unavailable. Showing the last reading." : "CPU is measured between readings. A quiet process may still have work open."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func processRow(_ process: MemorySampler.ProcessMemory, app: AppMemory) -> some View {
        let action = ProcessExit.action(for: process, in: app)
        let name = process.name.isEmpty ? "Process" : process.name
        let cpu = process.cpuPercent.map { value in
            value < 0.1 ? "Low CPU (<0.1%)" : String(format: "%.1f%% CPU", value)
        } ?? "Measuring CPU…"
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .help(name)
                Text(scope == .topApps ? "\(app.name) · PID \(String(process.pid))" : "PID \(String(process.pid)) · \(cpu)")
                    .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(process.footprint.map(MemoryFormat.bytes) ?? "Unavailable")
                .font(.system(size: 12)).monospacedDigit()
            Group {
                if action == .unavailable {
                    Text("Protected").font(.system(size: 10)).foregroundStyle(.secondary)
                        .help("This process is unavailable for exit from Memory Monitor.")
                } else {
                    Button(action == .quitApp ? "Quit…" : "Exit…") {
                        pending = Selection(app: app, process: process, action: action)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("\(action == .quitApp ? "Quit" : "Exit") \(name), PID \(String(process.pid))")
                    .disabled(requesting)
                }
            }
            .frame(width: 54, alignment: .trailing)
        }
        .frame(height: 42)
    }

    private func confirmation(_ selection: Selection) -> some View {
        let process = selection.process
        let quittingApp = selection.action == .quitApp
        let appName = selection.app.pids.contains(process.pid) ? selection.app.name : process.name
        return VStack(alignment: .leading, spacing: 12) {
            Text(quittingApp ? "Quit \(appName)?" : "Exit \(process.name)?")
                .font(.system(size: 17, weight: .semibold))
            Text("\(selection.app.name) · PID \(String(process.pid))")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            if let bytes = process.footprint {
                Text("Last measured footprint: \(MemoryFormat.bytes(bytes))")
                    .font(.system(size: 13)).monospacedDigit()
            }
            Text(quittingApp
                 ? "The app may ask you to save your work before it quits."
                 : "Exiting this process can interrupt work or lose unsaved changes. Its app may start it again.")
                .font(.system(size: 13))
            HStack {
                Button("Cancel") { pending = nil }
                    .keyboardShortcut(.cancelAction)
                Button(quittingApp ? "Quit App" : "Exit Process", role: .destructive) { request(selection) }
            }
            .padding(.top, 2)
            Spacer()
        }
    }

    private func request(_ selection: Selection) {
        guard !requesting else { return }
        pending = nil
        if scope == .topApps {
            guard !model.unavailable, candidates.contains(where: {
                $0.app.id == selection.app.id && $0.process.pid == selection.process.pid &&
                $0.process.startTime == selection.process.startTime && $0.action == selection.action
            }) else {
                status = "This process no longer meets the review criteria."
                return
            }
        }
        requesting = true
        let label = "\(selection.process.name) (PID \(String(selection.process.pid)))"
        status = "Waiting for \(label) to exit…"
        Task { @MainActor in
            let outcome = await ProcessExit.request(selection.process, in: selection.app)
            switch outcome {
            case .exited: status = "\(label) exited."
            case .stillRunning: status = "\(label) was still running five seconds after the request."
            case .unavailable: status = "\(label) is no longer available for this action."
            case .denied: status = "macOS declined the exit request for \(label)."
            case .unverified: status = "Exit requested for \(label). macOS could not confirm the result."
            }
            requesting = false
            model.refresh()
        }
    }
}
