import AppKit
import SwiftUI

@main
struct MemoryMonitorApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = MemoryMonitorDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class MemoryMonitorDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = MemoryModel()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem!
    private var statusObserver: Any?
    private var outsideClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = MemoryIcon.mark
            button.imagePosition = .imageLeading
            button.title = "RAM --"
            button.toolTip = "Memory Monitor"
            button.setAccessibilityLabel("Memory Monitor")
            button.target = self
            button.action = #selector(togglePopover)
        }
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let controller = NSHostingController(rootView: MemoryView(model: model))
        controller.preferredContentSize = NSSize(width: 390, height: 660)
        popover.contentViewController = controller
        popover.contentSize = controller.preferredContentSize
        statusObserver = model.$snapshot.receive(on: RunLoop.main).sink { [weak self] snapshot in
            guard let self, let button = self.statusItem.button else { return }
            button.title = snapshot.map { "RAM \(MemoryFormat.bytes($0.used))" } ?? "RAM --"
            button.setAccessibilityLabel(snapshot.map { "Memory Monitor, \(MemoryFormat.bytes($0.used)) used" } ?? "Memory Monitor")
        }
        model.start()
        if CommandLine.arguments.contains("--show") {
            DispatchQueue.main.async { [weak self] in self?.showPopover() }
        }
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        model.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidShow(_ notification: Notification) {
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            let clickLocation = NSEvent.mouseLocation
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let button = self.statusItem.button, let window = button.window,
                   window.convertToScreen(button.convert(button.bounds, to: nil)).contains(clickLocation) {
                    return
                }
                self.popover.performClose(nil)
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { showPopover() }
        return false
    }
}

enum MemoryIcon {
    static let mark: NSImage? = {
        guard let url = Bundle.main.url(forResource: "memory-stick", withExtension: "svg", subdirectory: "Icons"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        return image
    }()
}
