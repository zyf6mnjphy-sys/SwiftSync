import SwiftUI
import AppKit
import SwiftSyncCore

@main
enum SwiftSyncApplication {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

enum ManagementTab: String, CaseIterable, Identifiable {
    case rules = "同步规则", review = "预览与审核", history = "同步历史与日志", settings = "设置"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .rules: return "folder.badge.gearshape"; case .review: return "list.bullet.rectangle";
        case .history: return "clock.arrow.circlepath"; case .settings: return "gearshape" }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let coordinator = SyncCoordinator()
    @Published private(set) var suggestedRule: SyncRule?
    @Published var tab: ManagementTab = .rules
    @Published var editingRule: SyncRule?
    @Published var selectedRuleID: UUID?
    @Published private var launchAtLogin = LaunchAtLogin.isEnabled
    // ToolHub can change the agent independently. Only a user edit should save sync config.
    func refreshLogin() { launchAtLogin = LaunchAtLogin.isEnabled }
    var loginBinding: Binding<Bool> {
        Binding(get: { self.launchAtLogin }, set: {
            setLogin($0, engine: self.coordinator)
            self.refreshLogin()
        })
    }
    var showWindow: (() -> Void)?
    init() {
        Task { [weak self] in
            let suggestion = await Task.detached(priority: .utility) { CloudFolderDetector().suggestedRule() }.value
            self?.suggestedRule = suggestion
        }
    }
    func open(_ tab: ManagementTab = .rules) { self.tab = tab; showWindow?() }
    func edit(_ rule: SyncRule) { open(); editingRule = rule }
    func review(_ id: UUID) { selectedRuleID = id; open(.review); coordinator.preview(id) }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var item: NSStatusItem?
    private var panel: MenuBarPanel?
    private var management: NSWindow?
    private var bridgeStarted = false
    private var merged = false
    private lazy var bridge = ToolHubBridge(tool: "swiftsync", onMergedMode: { [weak self] in self?.setMerged($0) },
                                           onRequestStatus: { [weak self] in self?.publish() },
                                           onCommand: { [weak self] in self?.command($0, anchor: $1) })

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !ToolHubBridge.hasEarlierInstance(of: "com.personal.swiftsync") else { NSApp.terminate(nil); return }
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()
        model.showWindow = { [weak self] in self?.showManagement() }
        model.coordinator.onChange = { [weak self] in self?.refreshIntegration() }
        refreshIntegration()
        model.coordinator.start()
        MacUpdater.shared.start()
        if CommandLine.arguments.contains("--show-management") { showManagement() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        panel?.close(); model.coordinator.stop(); bridge.stop()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showManagement(); return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.coordinator.isBusy else { return .terminateNow }
        model.coordinator.stop()
        // Give streaming copies a moment to observe cooperative cancellation and remove their temporary file.
        Task { @MainActor in
            while model.coordinator.isBusy { try? await Task.sleep(for: .milliseconds(100)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    private func refreshIntegration() {
        if model.coordinator.config.joinToolHub {
            if !bridgeStarted { bridgeStarted = true; bridge.start() }
        } else {
            if bridgeStarted { bridge.stop(); bridgeStarted = false }
            setMerged(false)
        }
        publish()
    }
    private func setMerged(_ merged: Bool) {
        self.merged = merged && model.coordinator.config.joinToolHub
        if self.merged {
            panel?.close()
            if let item { NSStatusBar.system.removeStatusItem(item) }; item = nil
        } else if item == nil {
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            status.button?.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath.icloud", accessibilityDescription: "SwiftSync")
            status.button?.image?.isTemplate = true
            status.button?.setAccessibilityLabel("SwiftSync")
            status.button?.target = self; status.button?.action = #selector(togglePanel)
            item = status
        }
    }
    private func publish() {
        let engine = model.coordinator
        item?.button?.toolTip = "SwiftSync · \(engine.summary)"
        guard bridgeStarted else { return }
        bridge.publish(["title": "SwiftSync", "subtitle": engine.summary, "symbol": "arrow.triangle.2.circlepath.icloud",
                        "active": engine.isBusy, "enabled": !engine.config.globalPaused])
    }
    @objc private func togglePanel() {
        if panel?.isVisible == true { panel?.close() } else { openPanel(anchor: nil) }
    }
    @objc private func openMenuPanel() { openPanel(anchor: nil) }
    @objc private func openManagement() { model.open() }
    @objc private func openSettings() { model.open(.settings) }
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu(title: "SwiftSync"); appItem.submenu = appMenu
        for (title, action, key) in [("打开菜单面板", #selector(openMenuPanel), ""),
                                     ("管理窗口", #selector(openManagement), "1"),
                                     ("设置…", #selector(openSettings), ",")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; appMenu.addItem(item)
        }
        appMenu.addItem(MacUpdater.shared.menuItem())
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 SwiftSync", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        for (title, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"),
                                     ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                     ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        let windowItem = NSMenuItem(); main.addItem(windowItem)
        let window = NSMenu(title: "Window"); windowItem.submenu = window
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = window; NSApp.mainMenu = main
    }
    private func openPanel(anchor: NSRect?) {
        model.refreshLogin()
        let ownAnchor = item?.button.flatMap { button in button.window?.convertToScreen(button.convert(button.bounds, to: nil)) }
        let view = panel ?? MenuBarPanel(model: model)
        panel = view; view.show(anchor: anchor ?? ownAnchor)
    }
    private func command(_ action: String, anchor: NSRect?) {
        guard model.coordinator.config.joinToolHub else { return }
        switch action {
        case "openPanel": openPanel(anchor: anchor)
        case "closePanel": panel?.close()
        case "refresh", "sync": model.coordinator.syncAll()
        case "pause": model.coordinator.togglePause()
        case "openSettings": model.open(.settings)
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }
    private func showManagement() {
        panel?.close()
        model.refreshLogin()
        if management == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "SwiftSync"
            window.minSize = NSSize(width: 780, height: 560)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ManagementView(model: model, engine: model.coordinator))
            window.center(); management = window
        }
        NSApp.activate(ignoringOtherApps: true); management?.makeKeyAndOrderFront(nil)
    }
}
