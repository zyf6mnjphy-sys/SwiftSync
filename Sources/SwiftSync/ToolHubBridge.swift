import AppKit

/// Each child owns a copy of the ToolHub protocol so its build and runtime stay independent.
@MainActor
final class ToolHubBridge: NSObject {
    private nonisolated static let hubID = "com.personal.toolhub"
    private static let statusUpdate = Notification.Name("com.personal.toolhub.statusUpdate")
    private let center = DistributedNotificationCenter.default()
    private let workspaceCenter = NSWorkspace.shared.notificationCenter
    private let tool: String
    private let onMergedMode: (Bool) -> Void
    private let onRequestStatus: () -> Void
    private let onCommand: (String, NSRect?) -> Void
    private var hubPID: pid_t?
    private var exitMonitor: DispatchSourceProcess?
    private var mergedMode: Bool?

    init(
        tool: String,
        onMergedMode: @escaping (Bool) -> Void,
        onRequestStatus: @escaping () -> Void,
        onCommand: @escaping (String, NSRect?) -> Void
    ) {
        self.tool = tool
        self.onMergedMode = onMergedMode
        self.onRequestStatus = onRequestStatus
        self.onCommand = onCommand
        super.init()
    }

    func start() {
        center.addObserver(self, selector: #selector(mergedModeChanged(_:)),
                           name: Notification.Name("com.personal.toolhub.setMergedMode"),
                           object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(statusRequested(_:)),
                           name: Notification.Name("com.personal.toolhub.requestStatus"),
                           object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(commandReceived(_:)),
                           name: Notification.Name("com.personal.toolhub.command"),
                           object: nil, suspensionBehavior: .deliverImmediately)
        workspaceCenter.addObserver(self, selector: #selector(applicationTerminated(_:)),
                                    name: NSWorkspace.didTerminateApplicationNotification, object: nil)

        let hub = Self.runningHub
        if let hub { watchExit(of: hub.processIdentifier) }
        applyMergedMode(hub != nil && Self.readMergedMode())
        onRequestStatus()
    }

    func stop() {
        center.removeObserver(self)
        workspaceCenter.removeObserver(self)
        exitMonitor?.cancel()
        exitMonitor = nil
        hubPID = nil
    }

    func publish(_ status: [String: Any]) {
        var payload = status
        payload["tool"] = tool
        center.postNotificationName(Self.statusUpdate, object: nil, userInfo: payload, deliverImmediately: true)
    }

    static func hasEarlierInstance(of bundleID: String) -> Bool {
        let current = NSRunningApplication.current
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { app in
            guard !app.isTerminated, app.processIdentifier != current.processIdentifier else { return false }
            if let otherDate = app.launchDate, let currentDate = current.launchDate, otherDate != currentDate {
                return otherDate < currentDate
            }
            return app.processIdentifier < current.processIdentifier
        }
    }

    private static var runningHub: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: hubID).first { !$0.isTerminated }
    }

    private static func readMergedMode() -> Bool {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ToolHub/hub_mode.json")
        struct State: Decodable { let merged: Bool }
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data) else { return true }
        return state.merged
    }

    @objc private nonisolated func mergedModeChanged(_ note: Notification) {
        guard let merged = note.userInfo?["merged"] as? Bool else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let hub = Self.runningHub
            if let hub { self.watchExit(of: hub.processIdentifier) }
            self.applyMergedMode(merged && hub != nil)
        }
    }

    private func applyMergedMode(_ merged: Bool) {
        guard merged != mergedMode else { return }
        mergedMode = merged
        onMergedMode(merged)
    }

    private func watchExit(of pid: pid_t) {
        guard hubPID != pid else { return }
        exitMonitor?.cancel()
        hubPID = pid
        // Workspace can omit the termination of an LSUIElement app after SIGKILL.
        let monitor = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        monitor.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.hubExited(pid) }
        }
        exitMonitor = monitor
        monitor.activate()
    }

    private func hubExited(_ pid: pid_t) {
        // Ignore late notifications after a replacement hub has already set the mode.
        if let hubPID, hubPID != pid { return }
        exitMonitor?.cancel()
        exitMonitor = nil
        hubPID = nil
        applyMergedMode(false)
    }

    @objc private nonisolated func statusRequested(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in self?.onRequestStatus() }
    }

    @objc private nonisolated func commandReceived(_ note: Notification) {
        guard let target = note.userInfo?["tool"] as? String,
              let action = note.userInfo?["action"] as? String else { return }
        let anchor = Self.anchorRect(from: note)
        DispatchQueue.main.async { [weak self] in
            guard let self, target == self.tool || (target == "all" && action == "closePanel") else { return }
            self.onCommand(action, anchor)
        }
    }

    private nonisolated static func anchorRect(from note: Notification) -> NSRect? {
        guard let x = note.userInfo?["anchorX"] as? Double,
              let y = note.userInfo?["anchorY"] as? Double,
              let width = note.userInfo?["anchorW"] as? Double,
              let height = note.userInfo?["anchorH"] as? Double,
              x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return NSRect(x: x, y: y, width: width, height: height)
    }

    @objc private nonisolated func applicationTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == Self.hubID else { return }
        let pid = app.processIdentifier
        DispatchQueue.main.async { [weak self] in self?.hubExited(pid) }
    }
}
