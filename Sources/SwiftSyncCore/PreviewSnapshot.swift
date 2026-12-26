import Foundation

public enum PreviewFilter: String, CaseIterable, Sendable {
    case all = "全部", added = "新增", updated = "更新", deleted = "删除", skipped = "跳过"
}

/// Built once off the UI actor. Pages copy at most 200 rows; selecting a filter never scans the plan.
public struct PreviewSnapshot: Sendable {
    public static let pageSize = 200
    public let plan: SyncPlan
    public let transferBytes: Int64
    public let deletionCount: Int
    private let indices: [PreviewFilter: [Int]]
    public init(plan: SyncPlan) {
        self.plan = plan
        var indices: [PreviewFilter: [Int]] = [:]
        var bytes: Int64 = 0, deletes = 0
        for (index, operation) in plan.operations.enumerated() {
            let filter: PreviewFilter
            switch operation.action {
            case .add, .createDirectory: filter = .added
            case .update, .syncMetadata: filter = .updated
            case .delete, .pruneDirectory: filter = .deleted
            case .skip: filter = .skipped
            }
            indices[filter, default: []].append(index)
            if operation.action == .add || operation.action == .update { bytes += operation.source?.size ?? 0 }
            if operation.action == .delete { deletes += 1 }
        }
        self.indices = indices; transferBytes = bytes; deletionCount = deletes
    }
    public func count(_ filter: PreviewFilter) -> Int {
        filter == .all ? plan.operations.count : indices[filter]?.count ?? 0
    }
    public func pageCount(_ filter: PreviewFilter) -> Int { max(1, (count(filter) + Self.pageSize - 1) / Self.pageSize) }
    public func page(_ filter: PreviewFilter, number: Int) -> [PlannedOperation] {
        let number = min(max(0, number), pageCount(filter) - 1)
        let lower = number * Self.pageSize, upper = min(count(filter), lower + Self.pageSize)
        if filter == .all { return Array(plan.operations[lower..<upper]) }
        return (indices[filter] ?? [])[lower..<upper].map { plan.operations[$0] }
    }
}
