import Foundation

public struct SyncPlanner: Sendable {
    public typealias Inspector = @Sendable (URL) throws -> FileMetadata
    private let inspect: Inspector
    public init(inspector: @escaping Inspector = { try FileMetadata.read($0) }) { inspect = inspector }

    private struct Tree {
        var items: [String: FileMetadata] = [:]
        var protected: Set<String> = []
    }

    public func plan(rule: SyncRule, snapshot: RuleSnapshot? = nil, now: Date = Date(),
                     progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) throws -> SyncPlan {
        let reporter = ProgressThrottler<SyncProgress>(deliver: progress)
        var scanProgress = SyncProgress(currentFile: "", completedItems: 0, totalItems: 0,
                                        bytesProcessed: 0, phase: .scanning)
        reporter.submit(scanProgress)
        defer { reporter.finish() }
        try RuleValidator.validate(rule)
        let source = RuleValidator.canonicalURL(rule.sourcePath)
        let target = RuleValidator.canonicalURL(rule.destinationPath)
        let sourceRoot = try inspect(source)
        guard sourceRoot.kind == .directory, !sourceRoot.isPlaceholder else {
            throw SyncError("源目录不可用或尚未下载；未执行任何删除。")
        }
        let destinationRoot = try FileMetadata.optional(target)
        if let destinationRoot, destinationRoot.kind != .directory || destinationRoot.isPlaceholder {
            throw SyncError("目标必须是可用的本地目录。")
        }
        let matcher = IgnoreMatcher(patterns: rule.excludePatterns)
        let src = try scan(source, matcher: matcher, progress: &scanProgress, reporter: reporter)
        let dst = destinationRoot == nil ? Tree() : try scan(target, matcher: matcher, progress: &scanProgress, reporter: reporter)
        var operations: [PlannedOperation] = []
        var retry = false
        func append(_ path: String, _ action: SyncAction, _ reason: String) {
            operations.append(PlannedOperation(relativePath: path, action: action, reason: reason,
                                               source: src.items[path], destination: dst.items[path]))
        }
        func protected(_ path: String, by paths: Set<String>) -> Bool {
            if paths.contains(path) { return true }
            var ancestor = path[...]
            while let slash = ancestor.lastIndex(of: "/") {
                ancestor = ancestor[..<slash]
                if paths.contains(String(ancestor)) { return true }
            }
            return false
        }
        let conflictingDirectories = Set(src.items.compactMap { path, meta in
            meta.kind == .directory && dst.items[path].map({ $0.kind != .directory }) == true ? path : nil
        })
        let protectedDestination = dst.protected.union(conflictingDirectories)
        for path in src.items.keys.sorted() {
            try Task.checkCancellation()
            scanProgress.currentFile = path; reporter.submit(scanProgress)
            let meta = src.items[path]!
            let existing = dst.items[path]
            if meta.isPlaceholder {
                append(path, .skip, "skippedPlaceholder：云端占位文件，等待本地下载")
            } else if existing?.isPlaceholder == true {
                append(path, .skip, "skippedPlaceholder：目标为云端占位文件，保留并等待本地下载")
            } else if protected(path, by: protectedDestination) {
                append(path, .skip, "目标是符号链接、占位目录或类型冲突；保留原文件")
            } else if meta.kind == .symlink || meta.kind == .other {
                append(path, .skip, "忽略符号链接或特殊文件；不遍历外部路径")
            } else if meta.kind == .directory {
                if existing == nil { append(path, .createDirectory, "创建源目录") }
            } else if now.timeIntervalSince(meta.modificationTime) < rule.stabilityDelaySeconds {
                retry = true
                append(path, .skip, "skippedUnstable：文件仍在写入，稍后自动重试")
            } else if let existing, existing.kind != .file {
                append(path, .skip, "文件与目录类型冲突；请手动检查")
            } else if existing == nil {
                append(path, .add, "目标不存在")
            } else if meta.size != existing!.size {
                append(path, .update, "文件大小变化")
            } else if abs(meta.modificationTime.timeIntervalSince(existing!.modificationTime)) > 2 {
                if rule.verifyHashOnSameSizeDiffMtime {
                    let sourceHash = try FileMetadata.sha256(source.appendingPathComponent(path))
                    let targetHash = try FileMetadata.sha256(target.appendingPathComponent(path))
                    guard try inspect(source.appendingPathComponent(path)) == meta,
                          try inspect(target.appendingPathComponent(path)) == existing else {
                        throw SyncError("校验期间文件变化，请重新预览。")
                    }
                    append(path, sourceHash == targetHash ? .syncMetadata : .update,
                           sourceHash == targetHash ? "SHA-256 相同，仅校准修改时间" : "SHA-256 不同")
                } else { append(path, .update, "修改时间变化") }
            } else { append(path, .skip, "大小与修改时间一致") }
        }
        let sourceNonDirectories = Set(src.items.compactMap { $0.value.kind != .directory ? $0.key : nil })
        let protectedSource = src.protected.union(sourceNonDirectories)
        for path in dst.items.keys.sorted() where src.items[path] == nil {
            let meta = dst.items[path]!
            if protected(path, by: protectedSource) || meta.isPlaceholder || meta.kind == .symlink || meta.kind == .other {
                append(path, .skip, meta.isPlaceholder ? "skippedPlaceholder：保留目标云端占位文件" : "保留受保护路径")
            } else if rule.deletePolicy == .never {
                append(path, .skip, "只增改不删除")
            } else if meta.kind == .directory {
                append(path, .pruneDirectory, "仅在目录为空时清理")
            } else { append(path, .delete, "源文件已移除") }
        }
        // The previous baseline survives restarts, but belongs only to this exact folder pair.
        let previousCount = snapshot.map {
            $0.ruleID == rule.id && $0.sourcePath == source.path && $0.destinationPath == target.path ? $0.fileCount : 0
        } ?? 0
        let sourceFiles = src.items.filter { $0.value.kind == .file }
        let destinationCount = dst.items.values.filter { $0.kind == .file }.count
        let baseline = max(previousCount, destinationCount)
        let deletes = operations.filter { $0.action == .delete }.count
        let empty = deletes > 0 && sourceFiles.isEmpty && baseline > 0
        let percent = Double(deletes) / Double(max(1, baseline)) * 100
        let threshold = deletes >= rule.massDeleteMinFiles && percent >= Double(rule.massDeleteThresholdPercent)
        let explanation: String? = empty ? "源目录没有文件；目标或上次快照仍有 \(baseline) 个文件，可能云盘未连接。"
            : threshold ? "待删除 \(deletes) / 基准 \(baseline) 个文件（\(Int(percent))%），达到批量删除阈值。" : nil
        guard sourceRoot.sameIdentity(as: try inspect(source)) else { throw SyncError("源目录在扫描期间变化。") }
        return SyncPlan(id: UUID(), rule: rule, createdAt: now, sourceRoot: sourceRoot,
                        destinationRoot: destinationRoot, sourceFiles: sourceFiles, operations: operations,
                        massDeleteGuardTripped: empty || threshold, guardExplanation: explanation,
                        needsFollowUpRetry: retry)
    }

    private func scan(_ root: URL, matcher: IgnoreMatcher, progress: inout SyncProgress,
                      reporter: ProgressThrottler<SyncProgress>) throws -> Tree {
        var tree = Tree()
        func visit(_ directory: URL, prefix: String) throws {
            try Task.checkCancellation()
            let before = try inspect(directory)
            guard before.kind == .directory, !before.isPlaceholder else { throw SyncError("扫描目录不可用：\(prefix)") }
            // contentsOfDirectory propagates access/IO errors; never interpret an unreadable tree as empty.
            let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            // lstat supplies identity AND SF_DATALESS in one call. resourceValues prefetch would add
            // redundant metadata IO, and cannot replace the no-follow/placeholder safety checks.
            for child in children {
                try Task.checkCancellation()
                let path = prefix.isEmpty ? child.lastPathComponent : prefix + "/" + child.lastPathComponent
                if matcher.matchesEntry(name: child.lastPathComponent, relativePath: path) { continue }
                let metadata = try inspect(child)
                tree.items[path] = metadata
                if metadata.kind == .file { progress.scannedFiles += 1 }
                progress.currentFile = path; reporter.submit(progress)
                if metadata.kind == .symlink || metadata.kind == .other || metadata.isPlaceholder {
                    tree.protected.insert(path)
                } else if metadata.kind == .directory { try visit(child, prefix: path) }
            }
            let after = try inspect(directory)
            guard before == after else { throw SyncError("扫描时目录内容变化，请重试：\(prefix.isEmpty ? "根目录" : prefix)") }
        }
        try visit(root, prefix: "")
        return tree
    }
}
