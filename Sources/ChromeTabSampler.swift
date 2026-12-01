import AppKit
import ApplicationServices
import Foundation

struct ChromeTabMemory: Identifiable, Sendable {
    let id: String
    let title: String
    let bytes: UInt64
    let shared: Bool
}

enum ChromeTabsResult: Sendable {
    case permissionRequired
    case chromeNotRunning
    case taskManagerNotOpen
    case unsupported(String)
    case ready([ChromeTabMemory])
}

final class ChromeTabSampler: Sendable {
    private let isAccessibilityTrusted: @Sendable () -> Bool
    private let isChromeRunning: @Sendable () -> Bool
    private let readTaskManager: @Sendable () -> ChromeTabsResult

    init(
        isAccessibilityTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        isChromeRunning: @escaping @Sendable () -> Bool = {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
                .contains { !$0.isTerminated }
        },
        readTaskManager: @escaping @Sendable () -> ChromeTabsResult = { ChromeTaskManagerReader.read() }
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isChromeRunning = isChromeRunning
        self.readTaskManager = readTaskManager
    }

    // Called only on an explicit refresh. This never requests Accessibility permission.
    func sample() -> ChromeTabsResult {
        guard isAccessibilityTrusted() else { return .permissionRequired }
        guard isChromeRunning() else { return .chromeNotRunning }
        return readTaskManager()
    }
}

// Values are rounded display values. A shared value is the process footprint,
// not a measurement attributable to the individual tab.
enum ChromeTaskManagerParser {
    struct Row: Equatable {
        let cells: [String?]
    }

    struct Table: Equatable {
        let categorySelected: Bool
        let search: String?
        let headings: [String]
        let rows: [Row]
    }

    static let selectionMessage = "Select Tabs and extensions and clear the search in Chrome Task Manager, then refresh."
    static let structureMessage = "Chrome Task Manager did not expose a readable visible table. Open its normal list and refresh."
    static let groupMessage = "Chrome Task Manager did not expose an unambiguous memory value or process group. Inspect the rows in Task Manager and refresh."

    static func columns(_ headings: [String]) -> (task: Int, memory: Int, pid: Int)? {
        func matches(_ heading: String, _ name: String) -> Bool {
            let plain = heading.hasPrefix("Column ") ? String(heading.dropFirst(7)) : heading
            return plain == name || plain == "\(name) sorted in ascending order" || plain == "\(name) sorted in descending order"
        }
        let tasks = headings.indices.filter { matches(headings[$0], "Task") }
        let memories = headings.indices.filter { matches(headings[$0], "Memory footprint") }
        let pids = headings.indices.filter { matches(headings[$0], "Process ID") }
        guard tasks.count == 1, memories.count == 1, pids.count == 1 else { return nil }
        return (tasks[0], memories[0], pids[0])
    }

    // Chrome can expose visible cells directly under the table rather than in rows.
    static func groupVisibleCells(_ cells: [CGRect], headings: [CGRect], area: CGRect) -> [[Int]]? {
        let visible = cells.indices.filter {
            let bounds = cells[$0]
            return bounds.minY >= area.minY && bounds.maxY <= area.maxY && bounds.intersects(area)
        }.sorted { cells[$0].minY < cells[$1].minY }
        var groups: [[Int]] = []
        for index in visible {
            if let last = groups.last, let first = last.first, abs(cells[first].minY - cells[index].minY) <= 1 {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        var previousBottom = -Double.infinity
        for groupIndex in groups.indices {
            groups[groupIndex].sort { cells[$0].minX < cells[$1].minX }
            let group = groups[groupIndex]
            guard group.count == headings.count, let first = group.first,
                  cells[first].minY >= previousBottom - 1 else { return nil }
            for (column, index) in group.enumerated() {
                let bounds = cells[index]
                guard abs(bounds.minY - cells[first].minY) <= 1,
                      abs(bounds.maxY - cells[first].maxY) <= 1,
                      bounds.midX >= headings[column].minX - 2,
                      bounds.midX <= headings[column].maxX + 2 else { return nil }
            }
            previousBottom = cells[first].maxY
        }
        return groups
    }

    static func parse(_ table: Table) -> ChromeTabsResult {
        guard table.categorySelected, let search = table.search, search.isEmpty else {
            return .unsupported(selectionMessage)
        }
        guard let columns = columns(table.headings), !table.rows.isEmpty else {
            return .unsupported(structureMessage)
        }
        var tabs: [ChromeTabMemory] = []
        var currentFootprint: UInt64?
        var groupTabIndices: [Int] = []
        var processIDs = Set<String>()
        for (index, row) in table.rows.enumerated() {
            guard row.cells.count == table.headings.count,
                  let task = row.cells[columns.task], !task.isEmpty,
                  let memory = row.cells[columns.memory], let pid = row.cells[columns.pid],
                  isKnownTask(task) else {
                return .unsupported(groupMessage)
            }
            let prefix: String? = task.hasPrefix("Tab: ") ? "Tab: " : (task.hasPrefix("Incognito Tab: ") ? "Incognito Tab: " : nil)
            if memory.isEmpty && pid.isEmpty {
                guard let bytes = currentFootprint else { return .unsupported(groupMessage) }
                for tabIndex in groupTabIndices {
                    let tab = tabs[tabIndex]
                    tabs[tabIndex] = ChromeTabMemory(id: tab.id, title: tab.title, bytes: tab.bytes, shared: true)
                }
                if let prefix {
                    let title = String(task.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { return .unsupported(groupMessage) }
                    tabs.append(ChromeTabMemory(id: "row:\(index)", title: prefix == "Tab: " ? title : "Private: \(title)", bytes: bytes, shared: true))
                    groupTabIndices.append(tabs.count - 1)
                }
                continue
            }
            guard !memory.isEmpty, !pid.isEmpty,
                  pid.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let numericPID = UInt64(pid), numericPID > 0,
                  processIDs.insert(String(numericPID)).inserted,
                  let bytes = parseFootprint(memory) else {
                return .unsupported(groupMessage)
            }
            currentFootprint = bytes
            groupTabIndices = []
            if let prefix {
                let title = String(task.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return .unsupported(groupMessage) }
                tabs.append(ChromeTabMemory(id: "row:\(index)", title: prefix == "Tab: " ? title : "Private: \(title)", bytes: bytes, shared: false))
                groupTabIndices.append(tabs.count - 1)
            }
        }
        return .ready(tabs.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes })
    }

    static func sameRows(_ first: Table, _ second: Table) -> Bool {
        guard first.categorySelected == second.categorySelected, first.search == second.search,
              first.headings == second.headings, first.rows.count == second.rows.count else { return false }
        guard let columns = columns(first.headings) else {
            return first.rows.isEmpty && second.rows.isEmpty
        }
        return zip(first.rows, second.rows).allSatisfy { left, right in
            guard left.cells.count == first.headings.count, right.cells.count == first.headings.count,
                  let leftMemory = left.cells[columns.memory], let rightMemory = right.cells[columns.memory] else { return false }
            return left.cells[columns.task] == right.cells[columns.task]
                && left.cells[columns.pid] == right.cells[columns.pid]
                && leftMemory.isEmpty == rightMemory.isEmpty
        }
    }

    private static func isKnownTask(_ task: String) -> Bool {
        let names = ["Browser", "GPU Process", "Spare Renderer", "Renderer", "Network Service", "Storage Service"]
        let prefixes = ["Tab: ", "App: ", "Extension: ", "Subframe: ", "Tool: ", "Utility: ",
                        "Background App: ", "Background Page: ", "Service Worker: ", "Shared Worker: ",
                        "Dedicated Worker: ", "Plugin: ", "Prerender: ", "Back/Forward Cached Page: ",
                        "Back/Forward Cached Subframe: ", "Incognito Extension: ",
                        "Incognito Tab: ", "Incognito Subframe: ", "Incognito App: ",
                        "PDF Subframe: ", "Incognito PDF Subframe: "]
        return names.contains(task) || prefixes.contains { task.hasPrefix($0) }
    }

    static func parseFootprint(_ value: String) -> UInt64? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .replacingOccurrences(of: "\u{202f}", with: " ")
        let pattern = #"^(0|[1-9][0-9]{0,2}(,[0-9]{3})+|[1-9][0-9]*)(\.[0-9])? (B|kB|KB|MB|GB|TB|PB)$"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let parts = text.components(separatedBy: " ")
        guard parts.count == 2 else { return nil }
        let multiplier: UInt64
        switch parts[1] {
        case "B": multiplier = 1
        case "kB", "KB": multiplier = 1 << 10
        case "MB": multiplier = 1 << 20
        case "GB": multiplier = 1 << 30
        case "TB": multiplier = 1 << 40
        case "PB": multiplier = 1 << 50
        default: return nil
        }
        let digits = parts[0].replacingOccurrences(of: ",", with: "").split(separator: ".")
        guard let whole = UInt64(digits[0]), !(multiplier == 1 && digits.count > 1) else { return nil }
        let (wholeBytes, overflow) = whole.multipliedReportingOverflow(by: multiplier)
        guard !overflow else { return nil }
        let fraction = digits.count == 2 ? UInt64(digits[1])! : 0
        let (bytes, additionOverflow) = wholeBytes.addingReportingOverflow((fraction * multiplier + 5) / 10)
        return additionOverflow ? nil : bytes
    }
}

private enum ChromeTaskManagerReader {
    private enum Attribute {
        case value(CFTypeRef), noValue, unavailable, failed
    }

    static func read() -> ChromeTabsResult {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
            .filter { !$0.isTerminated }
        guard !apps.isEmpty else { return .chromeNotRunning }
        var matches: [AXUIElement] = []
        for app in apps {
            let application = AXUIElementCreateApplication(app.processIdentifier)
            guard let windows = elements(application, kAXWindowsAttribute) else {
                return .unsupported("Allow Accessibility access and reopen Chrome Task Manager, then refresh.")
            }
            for window in windows {
                // Only window titles are read until the exact Task Manager is found.
                guard let title = string(window, kAXTitleAttribute) else {
                    return .unsupported("Chrome windows could not be identified. Reopen Chrome Task Manager, then refresh.")
                }
                if title == "Task manager" { matches.append(window) }
            }
        }
        guard !matches.isEmpty else { return .taskManagerNotOpen }
        guard matches.count == 1 else { return .unsupported("Make a single Chrome Task Manager window available, then refresh.") }
        guard let first = snapshot(matches[0]), let second = snapshot(matches[0]) else {
            return .unsupported(ChromeTaskManagerParser.structureMessage)
        }
        guard ChromeTaskManagerParser.sameRows(first, second) else {
            return .unsupported("Chrome Task Manager rows changed during refresh. Try again.")
        }
        return ChromeTaskManagerParser.parse(second)
    }

    private static func snapshot(_ window: AXUIElement) -> ChromeTaskManagerParser.Table? {
        // Stop before the table so control discovery never reads offscreen rows.
        guard let nodes = descendants(window, stoppingAtTable: true) else { return nil }
        let groups = nodes.filter { string($0, kAXRoleAttribute) == kAXTabGroupRole as String }
        let fields = nodes.filter { string($0, kAXRoleAttribute) == kAXTextFieldRole as String }
        let areas = nodes.filter { string($0, kAXRoleAttribute) == kAXScrollAreaRole as String }
        guard groups.count == 1, areas.count == 1, fields.count == 1,
              let groupChildren = elements(groups[0], kAXChildrenAttribute), groupChildren.count == 3,
              groupChildren.allSatisfy({ ["AXTab", "AXRadioButton", "AXButton"].contains(string($0, kAXRoleAttribute) ?? "") }) else { return nil }
        let category = groupChildren.filter { labels($0).contains("Tabs and extensions") }
        guard category.count == 1, groupChildren.contains(where: { labels($0).contains("Browser") }),
              groupChildren.contains(where: { labels($0).contains("All tasks") }) else { return nil }
        let selected = number(category[0], kAXSelectedAttribute)?.boolValue
            ?? number(category[0], kAXValueAttribute)?.boolValue ?? false
        let searchLabels = ["Search for any process from the list", "Search for any process from the list."]
        let searches = fields.filter { element in labels(element).contains { searchLabels.contains($0) } }
        guard searches.count == 1 else { return nil }
        let search = string(searches[0], kAXValueAttribute)
        guard selected, search == "" else {
            return ChromeTaskManagerParser.Table(categorySelected: selected, search: search, headings: [], rows: [])
        }
        guard let areaNodes = descendants(areas[0], stoppingAtTable: true),
              let area = frame(areas[0]) else { return nil }
        let tables = areaNodes.filter { string($0, kAXRoleAttribute) == kAXTableRole as String }
        guard tables.count == 1, let children = elements(tables[0], kAXChildrenAttribute),
              let header = children.first(where: { string($0, kAXRoleAttribute) == kAXRowRole as String }),
              let headerCells = elements(header, kAXChildrenAttribute) else { return nil }
        let headings = headerCells.compactMap { cellText($0) }
        guard headings.count == headerCells.count, let columns = ChromeTaskManagerParser.columns(headings) else { return nil }
        var tableRows = elements(tables[0], kAXVisibleRowsAttribute) ?? []
        if tableRows.isEmpty { tableRows = elements(tables[0], kAXRowsAttribute) ?? [] }
        if tableRows.isEmpty { tableRows = children }
        guard !tableRows.isEmpty, tableRows.count <= 10_000 else { return nil }
        // Inspect geometry first, and read text only after its cells are visible.
        let onScreenRows: [(AXUIElement, CGRect)] = tableRows.compactMap { row in
            guard !CFEqual(row, header), string(row, kAXRoleAttribute) == kAXRowRole as String else { return nil }
            guard let bounds = frame(row) else { return nil }
            guard bounds.minY >= area.minY, bounds.maxY <= area.maxY,
                  bounds.intersects(area) else { return nil }
            return (row, bounds)
        }
        let requiredColumns = Set([columns.task, columns.memory, columns.pid])
        var positionedRows: [(CGRect, [AXUIElement])] = []
        for (row, bounds) in onScreenRows {
            guard let cells = elements(row, kAXChildrenAttribute), cells.count == headings.count,
                  requiredColumns.allSatisfy({ frame(cells[$0]).map { area.contains($0) } ?? false }) else { return nil }
            positionedRows.append((bounds, cells))
        }
        let headerFrames = headerCells.compactMap { frame($0) }
        guard headerFrames.count == headings.count else { return nil }
        let directCells: [(AXUIElement, CGRect)] = children.compactMap { cell in
            guard string(cell, kAXRoleAttribute) == kAXCellRole as String,
                  let bounds = frame(cell) else { return nil }
            return (cell, bounds)
        }
        guard let groups = ChromeTaskManagerParser.groupVisibleCells(directCells.map(\.1), headings: headerFrames, area: area) else { return nil }
        for group in groups {
            let cells = group.map { directCells[$0].0 }
            guard requiredColumns.allSatisfy({ area.contains(directCells[group[$0]].1) }), let first = group.first else { return nil }
            positionedRows.append((directCells[first].1, cells))
        }
        var rows: [ChromeTaskManagerParser.Row] = []
        var previousBottom = -Double.infinity
        for (bounds, cells) in positionedRows.sorted(by: { $0.0.minY < $1.0.minY }) {
            guard bounds.minY >= previousBottom - 1 else { return nil }
            previousBottom = bounds.maxY
            rows.append(ChromeTaskManagerParser.Row(cells: cells.enumerated().map {
                requiredColumns.contains($0.offset) ? cellText($0.element) : nil
            }))
        }
        guard !rows.isEmpty else { return nil }
        return ChromeTaskManagerParser.Table(categorySelected: true, search: search, headings: headings, rows: rows)
    }

    private static func descendants(_ root: AXUIElement, stoppingAtTable: Bool) -> [AXUIElement]? {
        var pending: [(AXUIElement, Int)] = [(root, 0)]
        var result: [AXUIElement] = []
        while let (element, depth) = pending.popLast() {
            guard depth <= 20, result.count < 500, let role = string(element, kAXRoleAttribute) else { return nil }
            // Window titles can collide. Reject browser and web content before
            // examining control labels while looking for the Task Manager.
            if role == kAXToolbarRole as String || role == "AXWebArea" { return nil }
            result.append(element)
            if stoppingAtTable && role == kAXTableRole as String { continue }
            switch attribute(element, kAXChildrenAttribute) {
            case .value(let value):
                guard let children = value as? [AXUIElement] else { return nil }
                pending.append(contentsOf: children.reversed().map { ($0, depth + 1) })
            case .noValue, .unavailable: break
            case .failed: return nil
            }
        }
        return result
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> Attribute {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value.map { .value($0) } ?? .noValue
        case .noValue: return .noValue
        case .attributeUnsupported: return .unavailable
        default: return .failed
        }
    }

    private static func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement]? {
        guard case .value(let value) = attribute(element, name) else { return nil }
        return value as? [AXUIElement]
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        guard case .value(let value) = attribute(element, name) else { return nil }
        return value as? String
    }

    private static func number(_ element: AXUIElement, _ name: String) -> NSNumber? {
        guard case .value(let value) = attribute(element, name) else { return nil }
        return value as? NSNumber
    }

    private static func labels(_ element: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].compactMap { string(element, $0) }
    }

    private static func cellText(_ element: AXUIElement) -> String? {
        var empty = false
        for name in [kAXValueAttribute, kAXTitleAttribute] {
            switch attribute(element, name) {
            case .value(let value):
                guard let text = value as? String else { return nil }
                if !text.isEmpty { return text }
                empty = true
            case .noValue: empty = true
            case .unavailable: break
            case .failed: return nil
            }
        }
        return empty ? "" : nil
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard case .value(let position) = attribute(element, kAXPositionAttribute),
              case .value(let size) = attribute(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              point.x.isFinite, point.y.isFinite, dimensions.width.isFinite, dimensions.height.isFinite,
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(origin: point, size: dimensions)
    }
}
