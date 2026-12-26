import SwiftUI
import AppKit

@MainActor
final class MenuBarPanel {
    private let model: AppModel
    private var panel: NSPanel?
    private var anchor: NSRect?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    init(model: AppModel) { self.model = model }
    var isVisible: Bool { panel?.isVisible == true }

    func show(anchor: NSRect?) {
        close()
        self.anchor = anchor
        let hosting = NSHostingView(rootView: MenuPanelView(model: model, engine: model.coordinator).frame(width: 380))
        let size = hosting.fittingSize
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .popover; background.blendingMode = .behindWindow; background.state = .active
        background.wantsLayer = true; background.layer?.cornerRadius = 14; background.layer?.masksToBounds = true
        hosting.frame = background.bounds; hosting.autoresizingMask = [.width, .height]; background.addSubview(hosting)
        let window = KeyablePanel(contentRect: background.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "SwiftSync 菜单"; window.backgroundColor = .clear; window.isOpaque = false
        window.hasShadow = true; window.hidesOnDeactivate = false; window.becomesKeyOnlyIfNeeded = false
        window.level = .popUpMenu; window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.contentView = background; panel = window
        position(size: size); window.makeKeyAndOrderFront(nil)
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in self?.close() }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self, weak window] event in
            if event.type == .keyDown && event.keyCode == 53 { self?.close(); return nil }
            if event.type != .keyDown && event.window != window,
               self?.anchor?.contains(NSEvent.mouseLocation) != true { self?.close() }
            return event
        }
    }
    func close() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil; localMonitor = nil; panel?.orderOut(nil); panel = nil
    }
    private func position(size: NSSize) {
        let center = anchor.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let height = min(size.height, visible.height - 12)
        let x = min(max((anchor?.midX ?? visible.maxX - 190) - 190, visible.minX + 6), visible.maxX - 386)
        let y = max(visible.minY + 6, min(anchor?.minY ?? visible.maxY, visible.maxY) - height - 5)
        panel?.setFrame(NSRect(x: x, y: y, width: 380, height: height), display: true)
    }
}
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
