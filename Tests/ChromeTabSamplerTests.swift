import Foundation

enum ChromeTabSamplerTests {
    typealias Parser = ChromeTaskManagerParser

    private static let headings = ["Column Task", "Column Memory footprint", "Column CPU", "Column Network", "Column Process ID"]

    private static func row(_ task: String, _ memory: String?, _ pid: String?) -> Parser.Row {
        Parser.Row(cells: [task, memory, "0", "0", pid])
    }

    private static func table(_ rows: [Parser.Row], category: Bool = true, search: String? = "", headings: [String] = headings) -> Parser.Table {
        Parser.Table(categorySelected: category, search: search, headings: headings, rows: rows)
    }

    private static func unsupported(_ result: ChromeTabsResult, line: UInt = #line) {
        guard case .unsupported(let message) = result, !message.isEmpty else {
            preconditionFailure("Expected an actionable unsupported result", line: line)
        }
    }

    private static func ready(_ result: ChromeTabsResult, line: UInt = #line) -> [ChromeTabMemory] {
        guard case .ready(let tabs) = result else { preconditionFailure("Expected visible rows", line: line) }
        return tabs
    }

    static func testPermissionGateAndStoppedChrome() {
        let denied = ChromeTabSampler(
            isAccessibilityTrusted: { false },
            isChromeRunning: { preconditionFailure("Read before permission") },
            readTaskManager: { preconditionFailure("Read before permission") }
        )
        guard case .permissionRequired = denied.sample() else { preconditionFailure("Expected permissionRequired") }
        let stopped = ChromeTabSampler(
            isAccessibilityTrusted: { true }, isChromeRunning: { false },
            readTaskManager: { preconditionFailure("Read while stopped") }
        )
        guard case .chromeNotRunning = stopped.sample() else { preconditionFailure("Expected chromeNotRunning") }
        let closed = ChromeTabSampler(isAccessibilityTrusted: { true }, isChromeRunning: { true }, readTaskManager: { .taskManagerNotOpen })
        guard case .taskManagerNotOpen = closed.sample() else { preconditionFailure("Expected taskManagerNotOpen") }
        let background = DispatchQueue(label: "sampler-check").sync { closed.sample() }
        guard case .taskManagerNotOpen = background else { preconditionFailure("Background call failed") }
    }

    static func testVisibleRowsAreSortedAndDuplicateTitlesRemainDistinct() {
        let result = ready(Parser.parse(table([
            row("Tab: Library", "200 MB", "12"),
            row("Extension: Dictionary", "1.0 GB", "20"),
            row("Tab: Library", "500 MB", "31")
        ])))
        precondition(result.map(\.bytes) == [500 * 1_048_576, 200 * 1_048_576])
        precondition(result.map(\.title) == ["Library", "Library"])
        precondition(Set(result.map(\.id)).count == 2)
        precondition(result.allSatisfy { !$0.shared })
        let privateTabs = ready(Parser.parse(table([row("Incognito Tab: Library", "8 MB", "41")])))
        precondition(privateTabs.count == 1 && privateTabs[0].title == "Private: Library")
    }

    static func testSharedProcessIsMarkedForVisibleMembers() {
        let result = ready(Parser.parse(table([
            row("Tab: Garden", "1.0 GB", "10"),
            row("Tab: Library", "", ""),
            row("Subframe: sample.test", "", ""),
            row("Tab: Notes", "500 MB", "11")
        ])))
        precondition(result.count == 3 && result[0].title == "Garden" && result[0].shared)
        precondition(result[0].bytes == 1_073_741_824 && result[1].title == "Library" && result[1].shared)
        precondition(result[1].bytes == result[0].bytes && !result[2].shared)
        let partial = ready(Parser.parse(table([
            row("Tab: Garden", "1.0 GB", "10")
        ])))
        precondition(partial.count == 1 && !partial[0].shared)
        let pair = ready(Parser.parse(table([
            row("App: Garden", "1.0 GB", "10"),
            row("Tab: Library", "", "")
        ])))
        precondition(pair.count == 1 && pair[0].title == "Library" && pair[0].shared)
        precondition(ready(Parser.parse(table([row("PDF Subframe: document", "8 MB", "22"), row("Tab: Notes", "4 MB", "23")]))).count == 1)
    }

    static func testSelectionAndHeadingsFailClosed() {
        let rows = [row("Tab: Library", "8 MB", "10")]
        unsupported(Parser.parse(table(rows, category: false)))
        unsupported(Parser.parse(table(rows, search: "Library")))
        unsupported(Parser.parse(table(rows, search: nil)))
        unsupported(Parser.parse(table(rows, headings: ["Column Task", "Column Memory", "Column CPU", "Column Network", "Column Process ID"])))
        unsupported(Parser.parse(table(rows, headings: ["Column Task", "Column Memory footprint", "Column Memory footprint", "Column Network", "Column Process ID"])))
        unsupported(Parser.parse(table([])))
        let sorted = ["Column Task", "Column Memory footprint sorted in descending order", "Column CPU", "Column Network", "Column Process ID"]
        precondition(ready(Parser.parse(table(rows, headings: sorted))).count == 1)
    }

    static func testAmbiguousAttributionFailsClosed() {
        let valid = row("Tab: Library", "8 MB", "10")
        unsupported(Parser.parse(table([valid, row("Tab: Garden", nil, "11")])))
        unsupported(Parser.parse(table([valid, row("Tab: Garden", "8 MB", nil)])))
        unsupported(Parser.parse(table([valid, row("Tab: Garden", "8 MB", "10")])))
        unsupported(Parser.parse(table([row("Tab: Garden", "", "")])))
        unsupported(Parser.parse(table([valid, row("Tab: Garden", "", "11")])))
        unsupported(Parser.parse(table([row("Pestaña: Library", "8 MB", "10")])))
        unsupported(Parser.parse(table([row("Tab: ", "8 MB", "10")])))
    }

    static func testSnapshotIdentityIgnoresChangingMeasurements() {
        let first = table([row("Tab: Library", "8 MB", "10")])
        let changed = table([Parser.Row(cells: ["Tab: Library", "9 MB", "12", "30", "10"])])
        precondition(Parser.sameRows(first, changed))
        precondition(!Parser.sameRows(first, table([row("Tab: Library", "9 MB", "11")])))
        precondition(!Parser.sameRows(first, table([row("Tab: Garden", "9 MB", "10")])))
        precondition(!Parser.sameRows(first, table([row("Tab: Library", "", "10")])))
        let sharedFirst = table([row("Tab: Library", "8 MB", "10"), row("Tab: Garden", "", "")])
        let sharedChanged = table([row("Tab: Library", "9 MB", "10"), row("Tab: Garden", "", "")])
        precondition(Parser.sameRows(sharedFirst, sharedChanged))
    }

    static func testVisibleCellGeometry() {
        let area = CGRect(x: 0, y: 0, width: 300, height: 100)
        let headings = (0..<3).map { CGRect(x: $0 * 100, y: 0, width: 100, height: 20) }
        let cells = [
            CGRect(x: 100, y: 20, width: 100, height: 30),
            CGRect(x: 200, y: 20, width: 100, height: 30),
            CGRect(x: 0, y: 20, width: 100, height: 30),
            CGRect(x: 0, y: 120, width: 100, height: 30),
            CGRect(x: 200, y: 50, width: 100, height: 30),
            CGRect(x: 0, y: 50, width: 100, height: 30),
            CGRect(x: 100, y: 50, width: 100, height: 30)
        ]
        precondition(Parser.groupVisibleCells(cells, headings: headings, area: area) == [[2, 0, 1], [5, 6, 4]])
        precondition(Parser.groupVisibleCells(Array(cells.prefix(2)), headings: headings, area: area) == nil)
        let clipped = [CGRect(x: 0, y: 90, width: 100, height: 30)]
        precondition(Parser.groupVisibleCells(clipped, headings: headings, area: area) == [])
        let wrongColumns = [cells[2], cells[0], CGRect(x: 100, y: 20, width: 100, height: 30)]
        precondition(Parser.groupVisibleCells(wrongColumns, headings: headings, area: area) == nil)
    }

    static func testFootprintParsingAndOverflow() {
        precondition(Parser.parseFootprint("519 MB") == 519 * 1_048_576)
        precondition(Parser.parseFootprint("1.0 GB") == 1_073_741_824)
        precondition(Parser.parseFootprint("1.2 MB") == 1_258_291)
        precondition(Parser.parseFootprint("1,024 KB") == 1_048_576)
        precondition(Parser.parseFootprint("18,446,744,073,709,551,615 B") == UInt64.max)
        for value in ["", "-", "1 MB*", "1.25 MB", "1,2 MB", "-1 MB", "1 MiB", "16,384 PB"] {
            precondition(Parser.parseFootprint(value) == nil)
        }
    }

    static func runAll() {
        let tests: [(String, () -> Void)] = [
            ("permission and process gates", testPermissionGateAndStoppedChrome),
            ("visible rows", testVisibleRowsAreSortedAndDuplicateTitlesRemainDistinct),
            ("shared process", testSharedProcessIsMarkedForVisibleMembers),
            ("selection and headings", testSelectionAndHeadingsFailClosed),
            ("ambiguous attribution", testAmbiguousAttributionFailsClosed),
            ("snapshot identity", testSnapshotIdentityIgnoresChangingMeasurements),
            ("visible cell geometry", testVisibleCellGeometry),
            ("footprints and overflow", testFootprintParsingAndOverflow)
        ]
        for (name, test) in tests { test(); print("PASS: \(name)") }
    }
}
