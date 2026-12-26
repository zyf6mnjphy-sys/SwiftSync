import Foundation

enum LaunchAtLogin {
    private static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
    private static let url = directory.appendingPathComponent("com.personal.swiftsync.plist")
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: url.path) }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard Bundle.main.bundleURL.pathExtension == "app", let executable = Bundle.main.executableURL else {
                throw NSError(domain: "SwiftSync", code: 1, userInfo: [NSLocalizedDescriptionKey: "请从打包后的 SwiftSync.app 启用开机自启。"])
            }
            let plist: [String: Any] = ["Label": "com.personal.swiftsync", "ProgramArguments": [executable.path],
                                        "RunAtLoad": true, "ProcessType": "Interactive", "LimitLoadToSessionType": "Aqua"]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
