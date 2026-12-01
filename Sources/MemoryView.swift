import AppKit
@preconcurrency import ApplicationServices
import Combine
import SwiftUI
import Charts

struct MemoryHistoryPoint: Identifiable {
    let id = UUID()
    let time: Date
    let fraction: Double
}

@MainActor
final class MemoryModel: ObservableObject {
    @Published private(set) var snapshot: MemorySnapshot?
    @Published private(set) var history: [MemoryHistoryPoint] = []
    @Published private(set) var unavailable = false
    @Published private(set) var temperature: TemperatureReading?
    @Published private(set) var chromeTabs: ChromeTabsResult?
    @Published private(set) var chromeTabsLoading = false
    private let sampler = MemorySampler()
    private let temperatureSampler = TemperatureSampler()
    private let queue = DispatchQueue(label: "dev.braudyp.memorymonitor.sampling", qos: .utility)
    private var timer: Timer?
    private var sampling = false

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !sampling else { return }
        sampling = true
        let previous = unavailable ? nil : snapshot
        queue.async { [weak self, sampler, temperatureSampler] in
            let result = sampler.sample(previous: previous)
            let temperature = temperatureSampler.sample()
            DispatchQueue.main.async {
                guard let self else { return }
                self.sampling = false
                self.unavailable = result == nil
                self.temperature = temperature
                guard let result else { return }
                self.snapshot = result
                if result.total > 0 {
                    let now = Date()
                    self.history.append(MemoryHistoryPoint(time: now, fraction: min(1, Double(result.used) / Double(result.total))))
                    self.history.removeAll { $0.time < now.addingTimeInterval(-300) }
                }
            }
        }
    }

    func refreshChromeTabs() {
        guard !chromeTabsLoading else { return }
        chromeTabsLoading = true
        queue.async { [weak self] in
            let result = ChromeTabSampler().sample()
            DispatchQueue.main.async {
                self?.chromeTabs = result
                self?.chromeTabsLoading = false
            }
        }
    }
}

enum MemoryFormat {
    static func bytes(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.includesUnit = true
        return formatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
    }

    static func percent(_ value: UInt64, of total: UInt64) -> String {
        guard total > 0 else { return "--" }
        return "\(Int((Double(value) / Double(total) * 100).rounded()))%"
    }
}

struct MemoryView: View {
    @ObservedObject var model: MemoryModel
    @State private var appToQuit: AppMemory?
    @State private var showQuitConfirmation = false
    @State private var quitMessage: String?
    @State private var showChromeTabs = false
    @State private var processScope: ProcessListView.Scope?
    private let appColor = Color(red: 0.29, green: 0.57, blue: 0.98)
    private let wiredColor = Color(red: 0.61, green: 0.43, blue: 0.87)
    private let compressedColor = Color(red: 0.72, green: 0.62, blue: 0.94)
    private let otherColor = Color(red: 0.46, green: 0.48, blue: 0.58)
    private let cachedColor = Color(red: 0.43, green: 0.52, blue: 0.60)
    private let freeColor = Color.gray

    var body: some View {
        if let processScope {
            ProcessListView(model: model, scope: processScope) { self.processScope = $0 }
                .id(processScope)
        } else {
            overview
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().padding(.vertical, 13)
            if let snapshot = model.snapshot {
                content(snapshot)
            } else {
                Spacer()
                Text(model.unavailable ? "Memory data is unavailable." : "Reading memory…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
            Spacer(minLength: 4)
            if let quitMessage {
                Text(quitMessage)
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .padding(.bottom, 6)
            }
            Divider().padding(.bottom, 10)
            Button(action: openActivityMonitor) {
                Text("Open Activity Monitor…")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .controlSize(.large)
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 15)
        .frame(width: 390, height: 660, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Quit \(appToQuit?.name ?? "app")?", isPresented: $showQuitConfirmation, presenting: appToQuit) { app in
            Button("Quit", role: .destructive) {
                Task { @MainActor in
                    quitMessage = await ApplicationQuit.request(app)
                    model.refresh()
                }
            }
            Button("Cancel", role: .cancel) { appToQuit = nil }
        } message: { _ in
            Text("The app will be asked to quit normally. It may ask you to save your work.")
        }
    }

    private var header: some View {
        HStack {
            if let icon = MemoryIcon.mark {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            }
            Text("Memory")
                .font(.system(size: 19, weight: .semibold))
            Spacer()
            Menu {
                Button("Refresh") { model.refresh() }
                Divider()
                Button("Quit Memory Monitor") { NSApp.terminate(nil) }
            } label: {
                Text("•••")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 25, height: 25)
                    .overlay(Circle().strokeBorder(.secondary.opacity(0.65), lineWidth: 1))
                    .contentShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Memory Monitor options")
            .accessibilityLabel("Memory Monitor options")
        }
    }

    private func content(_ snapshot: MemorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(pressureColor(snapshot.pressure)).frame(width: 9, height: 9)
                Text("Memory Pressure:").fontWeight(.medium)
                Text(pressureText(snapshot.pressure)).foregroundStyle(pressureColor(snapshot.pressure)).fontWeight(.semibold)
                Spacer(minLength: 4)
                if let temperature = model.temperature {
                    Text("CPU E-core: \(Int(temperature.celsius.rounded()))°C")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help(temperature.label)
                        .accessibilityLabel("\(temperature.label), \(Int(temperature.celsius.rounded())) degrees Celsius")
                } else {
                    Text("Temp unavailable")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .font(.system(size: 13))

            HStack(alignment: .firstTextBaseline) {
                Text("\(Text(MemoryFormat.bytes(snapshot.used)).fontWeight(.semibold)) of \(MemoryFormat.bytes(snapshot.total)) used")
                Spacer()
                Text("Swap: \(MemoryFormat.bytes(snapshot.swapUsed))").foregroundStyle(.secondary)
            }
            .font(.system(size: 14))
            .padding(.top, 15)

            memoryBar(snapshot).padding(.top, 13).padding(.bottom, 10)
            breakdownRow("App Memory", value: snapshot.app, total: snapshot.total, color: appColor)
            breakdownRow("Wired Memory", value: snapshot.wired, total: snapshot.total, color: wiredColor)
            breakdownRow("Compressed", value: snapshot.compressed, total: snapshot.total, color: compressedColor)
            breakdownRow("Other", value: snapshot.other, total: snapshot.total, color: otherColor)
            breakdownRow("Cached", value: snapshot.cached, total: snapshot.total, color: cachedColor)
            breakdownRow("Free", value: snapshot.free, total: snapshot.total, color: freeColor)

            Divider().padding(.top, 11).padding(.bottom, 10)
            HStack {
                Text(showChromeTabs ? "Chrome Tabs" : "Applications by Memory")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if !showChromeTabs, !snapshot.apps.isEmpty {
                    Button("Processes") { processScope = .topApps }
                        .controlSize(.small)
                        .help("Review processes across the top apps by memory")
                }
                Button(showChromeTabs ? "Apps" : "Chrome Tabs") { showChromeTabs.toggle() }
                    .controlSize(.small)
            }
            if showChromeTabs {
                chromeTabContent
            } else {
                Text("Estimates include accessible helper processes")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                if snapshot.apps.isEmpty {
                    Text("No application memory data available.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(height: 135, alignment: .top)
                        .padding(.top, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(snapshot.apps.prefix(ProcessReview.topAppCount).enumerated()), id: \.element.id) { index, app in
                            appRow(app, rank: index + 1)
                        }
                    }
                    .frame(height: 150, alignment: .top)
                }
            }
            Divider().padding(.top, 4).padding(.bottom, 9)
            HStack {
                Text("Memory Used")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text("Last 5 minutes")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            memoryChart
                .padding(.top, 6)
            if model.unavailable {
                Text("Update unavailable. Showing last reading.")
                    .font(.system(size: 10)).foregroundStyle(.secondary).padding(.top, 3)
            }
        }
    }

    private var chromeTabContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            if model.chromeTabsLoading {
                Text("Reading Chrome Task Manager…")
                    .foregroundStyle(.secondary)
            } else if let result = model.chromeTabs {
                switch result {
                case .permissionRequired:
                    Text("Accessibility gives this app broad access. On refresh, Memory Monitor finds Chrome’s Task Manager and reads its visible rows.")
                    Button("Allow Access…") { requestAccessibility() }
                        .controlSize(.small)
                case .chromeNotRunning:
                    Text("Open Chrome and its Task Manager, then refresh.")
                case .taskManagerNotOpen:
                    Text("Open Chrome’s Task Manager, then refresh.")
                case .unsupported(let reason):
                    Text(reason)
                case .ready(let tabs):
                    if tabs.isEmpty {
                        Text("No tabs in the visible Task Manager rows.")
                    } else {
                        Text("Visible rows only; shared process values may repeat")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                        VStack(spacing: 0) {
                            ForEach(Array(tabs.prefix(5).enumerated()), id: \.element.id) { index, tab in
                                HStack(spacing: 8) {
                                    Text("\(index + 1)").foregroundStyle(.secondary).frame(width: 12, alignment: .leading)
                                    Text(tab.title).lineLimit(1).truncationMode(.tail)
                                    Spacer(minLength: 4)
                                    if tab.shared {
                                        Text("Shared").font(.system(size: 9)).foregroundStyle(.secondary)
                                    }
                                    Text(MemoryFormat.bytes(tab.bytes)).monospacedDigit()
                                }
                                .frame(height: 22)
                            }
                        }
                    }
                }
            } else {
                Text("In Chrome Task Manager, select Tabs and extensions, clear Search, sort Memory footprint highest first, and scroll to the top.")
                Text("Accessibility access is required. Visible rows can include private tabs. Data stays on this Mac.")
                    .foregroundStyle(.secondary)
            }
            if !model.chromeTabsLoading {
                Button("Refresh Tabs") { model.refreshChromeTabs() }
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .padding(.top, 6)
        .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 150, alignment: .topLeading)
    }

    private func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func memoryBar(_ snapshot: MemorySnapshot) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                barSegment(snapshot.app, total: snapshot.total, width: geometry.size.width, color: appColor)
                barSegment(snapshot.wired, total: snapshot.total, width: geometry.size.width, color: wiredColor)
                barSegment(snapshot.compressed, total: snapshot.total, width: geometry.size.width, color: compressedColor)
                barSegment(snapshot.other, total: snapshot.total, width: geometry.size.width, color: otherColor)
                barSegment(snapshot.cached, total: snapshot.total, width: geometry.size.width, color: cachedColor)
                barSegment(snapshot.free, total: snapshot.total, width: geometry.size.width, color: freeColor)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory breakdown")
        .accessibilityValue("App \(MemoryFormat.bytes(snapshot.app)), wired \(MemoryFormat.bytes(snapshot.wired)), compressed \(MemoryFormat.bytes(snapshot.compressed)), other \(MemoryFormat.bytes(snapshot.other)), cached \(MemoryFormat.bytes(snapshot.cached)), free \(MemoryFormat.bytes(snapshot.free))")
    }

    private func barSegment(_ value: UInt64, total: UInt64, width: CGFloat, color: Color) -> some View {
        color.frame(width: total > 0 ? width * min(1, CGFloat(value) / CGFloat(total)) : 0)
    }

    private func breakdownRow(_ title: String, value: UInt64, total: UInt64, color: Color) -> some View {
        HStack(spacing: 9) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
            Spacer()
            Text(MemoryFormat.bytes(value)).monospacedDigit()
            Text(MemoryFormat.percent(value, of: total))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 36, alignment: .trailing)
        }
        .font(.system(size: 12))
        .frame(height: 21)
        .accessibilityElement(children: .combine)
    }

    private func appRow(_ app: AppMemory, rank: Int) -> some View {
        HStack(spacing: 9) {
            Text("\(rank)")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(width: 12, alignment: .leading)
            if let url = app.bundleURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().interpolation(.high).frame(width: 22, height: 22)
                    .accessibilityHidden(true)
            } else {
                RoundedRectangle(cornerRadius: 5).fill(.secondary.opacity(0.25)).frame(width: 22, height: 22)
                    .accessibilityHidden(true)
            }
            Button(app.name) { processScope = .app(app.id) }
                .buttonStyle(.plain)
                .lineLimit(1).truncationMode(.tail)
                .help("Show processes for \(app.name)")
                .accessibilityLabel("Show processes for \(app.name)")
            Spacer(minLength: 4)
            Text(MemoryFormat.bytes(app.bytes)).monospacedDigit()
            if ApplicationQuit.canRequest(app) {
                Button("Quit…") {
                    appToQuit = app
                    showQuitConfirmation = true
                }
                    .font(.system(size: 10))
                    .controlSize(.small)
                    .accessibilityLabel("Quit \(app.name)")
            }
        }
        .font(.system(size: 12))
        .frame(height: 30)
    }

    private var memoryChart: some View {
        ZStack {
            if model.history.count >= 2 {
                Chart(model.history) { point in
                    AreaMark(x: .value("Time", point.time), y: .value("Memory used", point.fraction))
                        .foregroundStyle(Color.orange.opacity(0.18))
                    LineMark(x: .value("Time", point.time), y: .value("Memory used", point.fraction))
                        .foregroundStyle(Color.orange)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                .chartXScale(domain: Date().addingTimeInterval(-300)...Date())
                .chartYScale(domain: 0...1)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0.0, 0.5, 1.0]) { value in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.2))
                        AxisValueLabel {
                            if let number = value.as(Double.self) {
                                Text("\(Int(number * 100))%").font(.system(size: 9)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .accessibilityLabel("Memory used over the last five minutes")
                .accessibilityValue("Current usage \(Int((model.history.last?.fraction ?? 0) * 100)) percent")
            } else {
                RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(0.07))
                Text("Collecting memory history…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .frame(height: 62)
    }

    private func pressureText(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: return "Normal"
        case .warning: return "Elevated"
        case .critical: return "Critical"
        case .unknown: return "Unavailable"
        }
    }

    private func pressureColor(_ pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        case .unknown: return .secondary
        }
    }

    private func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
