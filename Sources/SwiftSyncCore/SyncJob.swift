import Foundation

struct SyncJobResult: Sendable {
    var plan: SyncPlan?
    var review: PreviewSnapshot?
    var record: SyncRunRecord?
    var history: HistoryUpdate?
    var fileCount: Int?
    var message: String?
    var error: String?
    var staleReview = false
}

/// The entire IO/CPU lifecycle, including cancellation/error history and snapshot merging, stays
/// in the detached utility task. Its result contains everything the UI needs to assign in memory.
enum SyncJob {
    static func run(rule: SyncRule, allRules: [SyncRule], planner: SyncPlanner, store: ConfigStore,
                    useClone: Bool, previewOnly: Bool, reviewed: SyncPlan?,
                    report: @escaping @Sendable (SyncProgress) -> Void) -> SyncJobResult {
        var result = SyncJobResult()
        var record = SyncRunRecord(rule: rule, dryRun: previewOnly)
        do {
            try Task.checkCancellation()
            try RuleValidator.validate(rule, among: allRules)
            let previous = try store.loadSnapshot(ruleID: rule.id)
            let plan = try planner.plan(rule: rule, snapshot: previous, progress: report)
            result.plan = plan; result.review = PreviewSnapshot(plan: plan)
            if let reviewed, !reviewed.matchesReview(plan) { result.staleReview = true; return result }
            record = SyncExecutor().execute(plan, useAPFSClone: useClone, dryRun: previewOnly,
                                            approvedPlanID: reviewed == nil ? nil : plan.id, progress: report)
            report(SyncProgress(currentFile: "正在保存历史与状态…", completedItems: 0, totalItems: 0,
                                bytesProcessed: record.bytesTransferred, phase: .saving,
                                scannedFiles: plan.sourceFiles.count))
            if record.status == .succeeded && !previewOnly {
                let sourcePath = RuleValidator.canonicalURL(rule.sourcePath).path
                let destinationPath = RuleValidator.canonicalURL(rule.destinationPath).path
                var synced: [String: FileMetadata] = [:]
                if let previous, previous.sourcePath == sourcePath, previous.destinationPath == destinationPath {
                    synced = previous.syncedFiles
                }
                // Preserve previously synced unstable/protected paths; add only installed/unchanged files.
                for op in plan.operations {
                    if op.action == .delete { synced.removeValue(forKey: op.relativePath) }
                    guard let source = op.source, source.kind == .file, !source.isPlaceholder else { continue }
                    if [.add, .update, .syncMetadata].contains(op.action)
                        || (op.action == .skip && op.reason == "大小与修改时间一致") {
                        synced[op.relativePath] = source
                    }
                }
                let snapshot = RuleSnapshot(ruleID: rule.id, sourcePath: sourcePath,
                                            destinationPath: destinationPath, syncedFiles: synced)
                try store.saveSnapshot(snapshot)
                result.fileCount = snapshot.fileCount
            }
        } catch is CancellationError { record.status = .cancelled }
        catch {
            record.status = .failed; record.errors += 1; result.error = error.localizedDescription
            record.log(SyncFileEvent(relativePath: "", action: .skip, message: error.localizedDescription, isError: true))
        }
        report(SyncProgress(currentFile: "正在保存历史与状态…", completedItems: 0, totalItems: 0,
                            bytesProcessed: record.bytesTransferred, phase: .saving,
                            scannedFiles: result.plan?.sourceFiles.count ?? 0))
        result.record = record
        result.message = record.status == .cancelled ? "已取消" : record.events.last(where: { $0.isError })?.message
        do { result.history = try store.appendHistory(record) }
        catch { result.error = "历史保存失败：\(error.localizedDescription)" }
        return result
    }
}
