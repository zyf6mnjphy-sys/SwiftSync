import Foundation

public struct HistoryUpdate: Sendable {
    public let records: [SyncRunRecord]
    public let recentEvents: [RecentActivity]
    public let revision: UInt64
}

/// Each document is replaced atomically. Separate locks keep small config changes from waiting
/// behind history serialization. Snapshot/history access by the coordinator is always off-main.
public final class ConfigStore: @unchecked Sendable {
    public enum Access: Sendable { case loadConfig, saveConfig, loadSnapshot, saveSnapshot, loadHistory, appendHistory, decodeHistory, writeHistory }
    public let directory: URL
    private let configLock = NSLock()
    private let snapshotLock = NSLock()
    private let historyLock = NSLock()
    private var cachedHistory: [SyncRunRecord]?
    private var historyRevision: UInt64 = 0
    private let accessObserver: (@Sendable (Access) -> Void)?
    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SwiftSync", isDirectory: true),
                accessObserver: (@Sendable (Access) -> Void)? = nil) {
        self.directory = directory; self.accessObserver = accessObserver
    }
    public func loadConfig() throws -> AppConfig {
        accessObserver?(.loadConfig); configLock.lock(); defer { configLock.unlock() }
        return try read("config.json") ?? AppConfig()
    }
    public func saveConfig(_ config: AppConfig) throws {
        accessObserver?(.saveConfig); configLock.lock(); defer { configLock.unlock() }
        try write(config, to: "config.json")
    }
    public func loadSnapshot(ruleID: UUID) throws -> RuleSnapshot? {
        accessObserver?(.loadSnapshot); snapshotLock.lock(); defer { snapshotLock.unlock() }
        return try read("state/\(ruleID.uuidString).json")
    }
    public func saveSnapshot(_ snapshot: RuleSnapshot) throws {
        accessObserver?(.saveSnapshot); snapshotLock.lock(); defer { snapshotLock.unlock() }
        try write(snapshot, to: "state/\(snapshot.ruleID.uuidString).json")
    }
    public func loadHistory() throws -> [SyncRunRecord] { try historyState().records }
    public func historyState() throws -> HistoryUpdate {
        accessObserver?(.loadHistory); historyLock.lock(); defer { historyLock.unlock() }
        return try historyUpdate(loadCachedHistory())
    }
    @discardableResult public func appendHistory(_ record: SyncRunRecord) throws -> HistoryUpdate {
        accessObserver?(.appendHistory); historyLock.lock(); defer { historyLock.unlock() }
        var history = try loadCachedHistory()
        history.insert(record, at: 0)
        history = Array(history.prefix(100))
        accessObserver?(.writeHistory)
        try write(history, to: "history.json")
        // Publish the cache only after the atomic write succeeds.
        cachedHistory = history; historyRevision += 1
        return historyUpdate(history)
    }
    private func loadCachedHistory() throws -> [SyncRunRecord] {
        if let cachedHistory { return cachedHistory }
        accessObserver?(.decodeHistory)
        let history: [SyncRunRecord] = try read("history.json") ?? []
        cachedHistory = Array(history.prefix(100))
        return cachedHistory!
    }
    private func historyUpdate(_ records: [SyncRunRecord]) -> HistoryUpdate {
        HistoryUpdate(records: records, recentEvents: records.prefix(4).map(RecentActivity.init), revision: historyRevision)
    }
    private func read<T: Decodable>(_ path: String) throws -> T? {
        let url = directory.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(T.self, from: Data(contentsOf: url))
    }
    private func write<T: Encodable>(_ value: T, to path: String) throws {
        let url = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        if path == "config.json" { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        // Numeric dates retain subsecond precision for change and stale-plan detection.
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(value).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
