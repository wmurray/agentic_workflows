import AppKit
import SwiftUI
import TodoKit

/// Whether the panel floats above other windows. Kept across launches.
@MainActor
@Observable
final class Pin {
    private static let key = "keepOnTop"

    var isOn: Bool {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Pin.key)
            onChange?(isOn)
        }
    }

    @ObservationIgnored var onChange: ((Bool) -> Void)?

    init() {
        isOn = UserDefaults.standard.object(forKey: Pin.key) as? Bool ?? true
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store: TodoStore
    private let folder: URL
    private let showAtLaunch: Bool
    private let pin = Pin()
    private var watcher: FileWatcher?
    private var statusItem: NSStatusItem!
    private var panel: NSPanel!

    init(environment: [String: String], arguments: [String]) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        folder = environment["TODO_DIR"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? home.appendingPathComponent(".claude/todo")
        let script = environment["TODO_PY"].map { ($0 as NSString).expandingTildeInPath }
            ?? home.appendingPathComponent(".claude/lib/todo/todo.py").path
        var childEnvironment = environment
        childEnvironment["TODO_DIR"] = folder.path
        store = TodoStore(cli: TodoCLI(script: script, environment: childEnvironment))
        showAtLaunch = arguments.contains("--show")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: "To-do")
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        panel = makePanel()
        pin.onChange = { [weak self] _ in self?.applyPin() }
        applyPin()
        trackBadge()

        let store = store
        watcher = FileWatcher(folder: folder) {
            Task { @MainActor in await store.refresh() }
        }
        watcher?.start()
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in await store.refresh() }
        }
        Task { await store.refresh() }
        if showAtLaunch { showPanel() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        watcher?.stop()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 560),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.title = "To-do"
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: PanelView(store: store, pin: pin))
        if !panel.setFrameUsingName("TodoPanel") { panel.center() }
        panel.setFrameAutosaveName("TodoPanel")
        return panel
    }

    private func applyPin() {
        panel.isFloatingPanel = pin.isOn
        panel.level = pin.isOn ? .floating : .normal
    }

    private func trackBadge() {
        withObservationTracking {
            let view = store.view
            let badge = view?.badge ?? ""
            statusItem.button?.title = badge
            statusItem.button?.imagePosition = badge.isEmpty ? .imageOnly : .imageLeading
            statusItem.button?.toolTip = store.refreshError
                ?? view.map { $0.total > 0 ? "\($0.confirmed) of \($0.total) done" : "No list yet" }
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackBadge() }
        }
    }

    private func showPanel() {
        Task { await store.refresh() }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            statusItem.menu = menu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else if panel.isVisible {
            panel.orderOut(nil)
        } else {
            showPanel()
        }
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        let show = NSMenuItem(title: panel.isVisible ? "Hide Panel" : "Show Panel", action: #selector(togglePanel), keyEquivalent: "")
        let top = NSMenuItem(title: "Keep on Top", action: #selector(togglePin), keyEquivalent: "")
        top.state = pin.isOn ? .on : .off
        let refresh = NSMenuItem(title: "Refresh", action: #selector(refreshNow), keyEquivalent: "r")
        for item in [show, top, refresh] {
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit To-do Panel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    @objc private func togglePanel() {
        if panel.isVisible { panel.orderOut(nil) } else { showPanel() }
    }

    @objc private func togglePin() {
        pin.isOn.toggle()
    }

    @objc private func refreshNow() {
        Task { await store.refresh() }
    }
}
