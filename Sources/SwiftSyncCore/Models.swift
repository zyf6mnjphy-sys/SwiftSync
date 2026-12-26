import Foundation

public enum DeletePolicy: String, Codable, CaseIterable, Sendable {
    case trash, archive, never
    public var title: String {
        switch self {
        case .trash: return "移到废纸篓（推荐）"
        case .archive: return "归档到 .SwiftSync_Trash"
        case .never: return "只增改不删除"
        }
    }
}

public struct SyncRule: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var sourcePath: String
    public var destinationPath: String
    public var enabled: Bool
    public var deletePolicy: DeletePolicy
    public var excludePatterns: [String]
    public var watchFSEvents: Bool
    public var reconcileIntervalMinutes: Int
    public var massDeleteThresholdPercent: Int
    public var massDeleteMinFiles: Int
    public var verifyHashOnSameSizeDiffMtime: Bool
    public var stabilityDelaySeconds: Double

    public init(id: UUID = UUID(), name: String = "新建同步规则", sourcePath: String = "",
                destinationPath: String = "", enabled: Bool = true, deletePolicy: DeletePolicy = .trash,
                excludePatterns: [String] = [], watchFSEvents: Bool = true,
                reconcileIntervalMinutes: Int = 30, massDeleteThresholdPercent: Int = 30,
                massDeleteMinFiles: Int = 10, verifyHashOnSameSizeDiffMtime: Bool = true,
                stabilityDelaySeconds: Double = 2.5) {
        self.id = id; self.name = name; self.sourcePath = sourcePath; self.destinationPath = destinationPath
        self.enabled = enabled; self.deletePolicy = deletePolicy; self.excludePatterns = excludePatterns
        self.watchFSEvents = watchFSEvents; self.reconcileIntervalMinutes = reconcileIntervalMinutes
        self.massDeleteThresholdPercent = massDeleteThresholdPercent; self.massDeleteMinFiles = massDeleteMinFiles
        self.verifyHashOnSameSizeDiffMtime = verifyHashOnSameSizeDiffMtime
        self.stabilityDelaySeconds = stabilityDelaySeconds
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var rules: [SyncRule] = []
    public var globalPaused = false
    public var launchAtLogin = false
    public var joinToolHub = false
    public var useAPFSClone = true
    public init() {}
}

public struct RuleSnapshot: Codable, Equatable, Sendable {
    public var ruleID: UUID
    public var sourcePath: String
    public var destinationPath: String
    public var syncedFiles: [String: FileMetadata]
    public var updatedAt: Date
    public var fileCount: Int { syncedFiles.count }
    public init(ruleID: UUID, sourcePath: String, destinationPath: String,
                syncedFiles: [String: FileMetadata], updatedAt: Date = Date()) {
        self.ruleID = ruleID; self.sourcePath = sourcePath; self.destinationPath = destinationPath
        self.syncedFiles = syncedFiles; self.updatedAt = updatedAt
    }
}

public enum SyncAction: String, Codable, CaseIterable, Sendable {
    case add, update, delete, syncMetadata, skip, pruneDirectory, createDirectory
    public var title: String {
        switch self {
        case .add: return "新增"
        case .update: return "更新"
        case .delete: return "删除"
        case .syncMetadata: return "校准时间"
        case .skip: return "跳过"
        case .pruneDirectory: return "清理空目录"
        case .createDirectory: return "新增目录"
        }
    }
}

public struct SyncFileEvent: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var timestamp = Date()
    public var relativePath: String
    public var action: SyncAction
    public var message: String
    public var isError: Bool
    public init(relativePath: String, action: SyncAction, message: String, isError: Bool = false) {
        self.relativePath = relativePath; self.action = action; self.message = message; self.isError = isError
    }
}

public enum SyncRunStatus: String, Codable, Sendable {
    case succeeded, massDeleteBlocked, failed, cancelled
    public var title: String {
        switch self {
        case .succeeded: return "已完成"
        case .massDeleteBlocked: return "需确认删除"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }
}

public struct SyncRunRecord: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var timestamp = Date()
    public var ruleID: UUID
    public var ruleName: String
    public var dryRun: Bool
    public var added = 0
    public var updated = 0
    public var deleted = 0
    public var skipped = 0
    public var errors = 0
    public var bytesTransferred: Int64 = 0
    public var apfsClonedCount = 0
    public var durationSeconds: Double = 0
    public var status: SyncRunStatus = .succeeded
    public var events: [SyncFileEvent] = []
    public var omittedEventCount = 0
    public init(rule: SyncRule, dryRun: Bool) {
        ruleID = rule.id; ruleName = rule.name; self.dryRun = dryRun
    }
    public mutating func log(_ event: SyncFileEvent) {
        // Keep errors and recent details bounded even on very large trees.
        if events.count == 2_000 { events.removeFirst(); omittedEventCount += 1 }
        events.append(event)
    }
}

public struct SyncProgress: Equatable, Sendable {
    public enum Phase: Sendable { case scanning, syncing, saving }
    public var phase: Phase
    public var scannedFiles: Int
    public var currentFile: String
    public var completedItems: Int
    public var totalItems: Int
    public var bytesProcessed: Int64
    public init(currentFile: String, completedItems: Int, totalItems: Int, bytesProcessed: Int64,
                phase: Phase = .syncing, scannedFiles: Int = 0) {
        self.phase = phase; self.scannedFiles = scannedFiles
        self.currentFile = currentFile; self.completedItems = completedItems
        self.totalItems = totalItems; self.bytesProcessed = bytesProcessed
    }
}

/// Small menu payloads, prepared alongside history rather than traversing file logs in view bodies.
public struct RecentActivity: Identifiable, Sendable {
    public let id: UUID
    public let ruleName: String
    public let timestamp: Date
    public let dryRun: Bool
    public let status: SyncRunStatus
    public init(_ record: SyncRunRecord) {
        id = record.id; ruleName = record.ruleName; timestamp = record.timestamp
        dryRun = record.dryRun; status = record.status
    }
}

public struct PlannedOperation: Identifiable, Equatable, Sendable {
    public var id: String { "\(action.rawValue):\(relativePath)" }
    public let relativePath: String
    public let action: SyncAction
    public let reason: String
    public let source: FileMetadata?
    public let destination: FileMetadata?
}

public struct SyncPlan: Identifiable, Sendable {
    public let id: UUID
    public let rule: SyncRule
    public let createdAt: Date
    public let sourceRoot: FileMetadata
    public let destinationRoot: FileMetadata?
    public let sourceFiles: [String: FileMetadata]
    public let operations: [PlannedOperation]
    public let massDeleteGuardTripped: Bool
    public let guardExplanation: String?
    public let needsFollowUpRetry: Bool
    public var plannedDeletes: [PlannedOperation] { operations.filter { $0.action == .delete } }
    public var transferBytes: Int64 {
        operations.filter { $0.action == .add || $0.action == .update }.reduce(0) { $0 + ($1.source?.size ?? 0) }
    }
    public func matchesReview(_ other: SyncPlan) -> Bool {
        rule == other.rule && operations == other.operations && sourceFiles == other.sourceFiles
            && sourceRoot.sameIdentity(as: other.sourceRoot)
            && ((destinationRoot == nil && other.destinationRoot == nil)
                || destinationRoot?.sameIdentity(as: other.destinationRoot) == true)
    }
}

public struct SyncError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
