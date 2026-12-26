import Foundation

public struct CloudFolderDetector: Sendable {
    public let home: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }
    public func nutstoreFolder() -> URL? { existing(home.appendingPathComponent("Nutstore Files")) }
    public func googleDriveFolders() -> [URL] {
        var candidates = [home.appendingPathComponent("我的云端硬盘"), home.appendingPathComponent("My Drive")]
        let storage = home.appendingPathComponent("Library/CloudStorage")
        let accounts = (try? FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil)) ?? []
        for account in accounts.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where account.lastPathComponent.hasPrefix("GoogleDrive-") {
            candidates += [account.appendingPathComponent("我的云端硬盘"), account.appendingPathComponent("My Drive")]
        }
        var seen = Set<String>()
        return candidates.compactMap(existing).filter { seen.insert($0.path).inserted }
    }
    public func suggestedRule() -> SyncRule? {
        guard let source = nutstoreFolder(), let drive = googleDriveFolders().first else { return nil }
        return SyncRule(name: "坚果云 → 谷歌云盘统一目录", sourcePath: source.path,
                        destinationPath: drive.appendingPathComponent("坚果云同步").path)
    }
    private func existing(_ url: URL) -> URL? {
        let resolved = RuleValidator.canonicalURL(url.path)
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: resolved.path, isDirectory: &directory) && directory.boolValue ? resolved : nil
    }
}
