import Foundation
import Darwin

/// An opened directory chain pins all mutations to checked directories, never through a symlink.
private final class SafeDirectory {
    let fd: Int32
    init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    static func root(_ url: URL, create: Bool) throws -> SafeDirectory {
        let rootFD = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { throw posix() }
        let root = SafeDirectory(fd: rootFD)
        return try root.descendant(url.pathComponents.filter { $0 != "/" }, create: create)
    }
    func descendant(_ components: [String], create: Bool) throws -> SafeDirectory {
        let duplicate = dup(fd)
        guard duplicate >= 0 else { throw Self.posix() }
        var directory = SafeDirectory(fd: duplicate)
        for name in components {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
                throw SyncError("无效的相对路径。")
            }
            if create && mkdirat(directory.fd, name, 0o755) != 0 && errno != EEXIST { throw Self.posix() }
            let next = openat(directory.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
            guard next >= 0 else { throw Self.posix() }
            directory = SafeDirectory(fd: next)
            guard !(try FileMetadata.readDescriptor(next)).isPlaceholder else {
                throw SyncError("目录为云端占位目录；请先使其在本地可用。")
            }
        }
        return directory
    }
    func parent(of path: String, create: Bool) throws -> (SafeDirectory, String) {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let name = components.last, !name.isEmpty, name != ".", name != "..", !name.contains("\0"),
              !path.hasPrefix("/") else { throw SyncError("不安全的相对路径。") }
        return (try descendant(Array(components.dropLast()), create: create), name)
    }
    func metadata(_ name: String) throws -> FileMetadata? {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw Self.posix()
        }
        // Use /dev/fd only for regular open descriptors elsewhere; lstat here must retain symlink identity.
        let kind: FileMetadata.Kind = info.st_mode & S_IFMT == S_IFREG ? .file
            : info.st_mode & S_IFMT == S_IFDIR ? .directory : info.st_mode & S_IFMT == S_IFLNK ? .symlink : .other
        return FileMetadata(kind: kind, size: info.st_size,
                            modificationTime: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                                + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000),
                            inode: info.st_ino, device: info.st_dev, flags: info.st_flags)
    }
    static func posix() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

public struct SyncExecutor: Sendable {
    private let cloneOperation: @Sendable (Int32, Int32, String) -> Bool
    public init() { cloneOperation = { fclonefileat($0, $1, $2, 0) == 0 } }
    init(cloneOperation: @escaping @Sendable (Int32, Int32, String) -> Bool) { self.cloneOperation = cloneOperation }

    public func execute(_ plan: SyncPlan, useAPFSClone: Bool = true, dryRun: Bool = false,
                        approvedPlanID: UUID? = nil,
                        progressInterval: TimeInterval = 0.125,
                        progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) -> SyncRunRecord {
        // Zero interval is reserved for synchronous per-chunk diagnostics/cancellation tests.
        let reporter = progressInterval > 0 ? ProgressThrottler<SyncProgress>(interval: progressInterval, deliver: progress) : nil
        let report: (SyncProgress) -> Void = { value in
            if let reporter { reporter.submit(value) } else { progress(value) }
        }
        defer { reporter?.finish() }
        report(SyncProgress(currentFile: "", completedItems: 0, totalItems: plan.operations.count, bytesProcessed: 0))
        let started = Date()
        var record = SyncRunRecord(rule: plan.rule, dryRun: dryRun)
        if plan.massDeleteGuardTripped && !dryRun && approvedPlanID != plan.id {
            record.status = .massDeleteBlocked
            record.log(SyncFileEvent(relativePath: "", action: .skip, message: plan.guardExplanation ?? "批量删除保护"))
            record.durationSeconds = Date().timeIntervalSince(started)
            return record
        }
        do {
            try Task.checkCancellation()
            try RuleValidator.validate(plan.rule)
            let sourceURL = RuleValidator.canonicalURL(plan.rule.sourcePath)
            let targetURL = RuleValidator.canonicalURL(plan.rule.destinationPath)
            guard plan.sourceRoot.sameIdentity(as: try FileMetadata.read(sourceURL)) else { throw SyncError("源目录已更换，请重新预览。") }
            let currentTarget = try FileMetadata.optional(targetURL)
            guard plan.destinationRoot == nil ? currentTarget == nil : plan.destinationRoot!.sameIdentity(as: currentTarget) else {
                throw SyncError("目标目录已更换，请重新预览。")
            }
            // Dry-run never creates a folder, adjusts metadata, trashes, or copies a byte.
            if dryRun {
                for (index, op) in plan.operations.enumerated() {
                    try Task.checkCancellation()
                    count(op.action, into: &record); record.log(event(op, message: op.reason))
                    report(SyncProgress(currentFile: op.relativePath, completedItems: index + 1,
                                        totalItems: plan.operations.count, bytesProcessed: 0))
                }
                record.status = plan.massDeleteGuardTripped ? .massDeleteBlocked : .succeeded
            } else {
                let source = try SafeDirectory.root(sourceURL, create: false)
                let target = try SafeDirectory.root(targetURL, create: true)
                let targetIdentity = try FileMetadata.readDescriptor(target.fd)
                var copyBuffer: [UInt8] = []
                // DateFormatter setup is relatively expensive; create the archive day once per run.
                let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd"; day.locale = Locale(identifier: "en_US_POSIX")
                let archiveDay = day.string(from: started)
                // Directories first, files next, then deletes, then deepest empty directories.
                let operations = plan.operations.sorted { a, b in
                    func priority(_ action: SyncAction) -> Int {
                        switch action { case .createDirectory: return 0; case .delete: return 2; case .pruneDirectory: return 3; default: return 1 }
                    }
                    let ap = priority(a.action), bp = priority(b.action)
                    if ap != bp { return ap < bp }
                    if a.action == .pruneDirectory { return a.relativePath.count > b.relativePath.count }
                    return a.relativePath < b.relativePath
                }
                for (index, op) in operations.enumerated() {
                    try Task.checkCancellation()
                    // Stop rather than write into a root that was replaced or disconnected mid-run.
                    if op.action != .skip {
                        guard plan.sourceRoot.sameIdentity(as: try FileMetadata.read(sourceURL)),
                              targetIdentity.sameIdentity(as: try FileMetadata.read(targetURL)) else {
                            throw SyncError("同步根目录变化，本次运行已停止。")
                        }
                    }
                    report(SyncProgress(currentFile: op.relativePath, completedItems: index,
                                          totalItems: operations.count, bytesProcessed: record.bytesTransferred))
                    do {
                        let previousBytes = record.bytesTransferred
                        let message = try apply(op, rule: plan.rule, source: source, target: target,
                                                targetURL: targetURL, archiveDay: archiveDay, useClone: useAPFSClone,
                                                copyBuffer: &copyBuffer, record: &record) { copied in
                            report(SyncProgress(currentFile: op.relativePath, completedItems: index,
                                                  totalItems: operations.count, bytesProcessed: previousBytes + copied))
                        }
                        record.log(event(op, message: message))
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        record.errors += 1; record.status = .failed
                        record.log(event(op, message: error.localizedDescription, isError: true))
                        // A failed copy must never be followed by destructive operations in the same run.
                        break
                    }
                    report(SyncProgress(currentFile: op.relativePath, completedItems: index + 1,
                                          totalItems: operations.count, bytesProcessed: record.bytesTransferred))
                }
                guard plan.sourceRoot.sameIdentity(as: try FileMetadata.read(sourceURL)),
                      targetIdentity.sameIdentity(as: try FileMetadata.read(targetURL)) else {
                    throw SyncError("同步根目录变化，本次运行已停止。")
                }
            }
        } catch is CancellationError { record.status = .cancelled }
        catch {
            record.status = .failed; record.errors += 1
            record.log(SyncFileEvent(relativePath: "", action: .skip, message: error.localizedDescription, isError: true))
        }
        record.durationSeconds = Date().timeIntervalSince(started)
        return record
    }

    private func apply(_ op: PlannedOperation, rule: SyncRule, source: SafeDirectory, target: SafeDirectory,
                       targetURL: URL, archiveDay: String, useClone: Bool, copyBuffer: inout [UInt8], record: inout SyncRunRecord,
                       copyProgress: (Int64) -> Void) throws -> String {
        if op.action == .skip { record.skipped += 1; return op.reason }
        let (parent, name) = try target.parent(of: op.relativePath, create: op.action == .add || op.action == .createDirectory)
        let current = try parent.metadata(name)
        if op.action != .pruneDirectory {
            guard current == op.destination else { throw SyncError("目标在预览后变化，已保留：\(op.relativePath)") }
        } else {
            guard op.destination?.sameIdentity(as: current) == true else { throw SyncError("目标目录已变化。") }
        }
        switch op.action {
        case .createDirectory:
            guard let (sp, sn) = try sourceParent(source, op.relativePath),
                  op.source?.sameIdentity(as: try sp.metadata(sn)) == true else { throw SyncError("源目录已变化。") }
            guard mkdirat(parent.fd, name, 0o755) == 0 else { throw SafeDirectory.posix() }
            return "已创建目录"
        case .add, .update, .syncMetadata:
            guard let (sourceParent, sourceName) = try sourceParent(source, op.relativePath),
                  try sourceParent.metadata(sourceName) == op.source, let metadata = op.source, !metadata.isPlaceholder else {
                throw SyncError("源文件在预览后变化，请重试。")
            }
            let input = openat(sourceParent.fd, sourceName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard input >= 0 else { throw SafeDirectory.posix() }
            defer { close(input) }
            guard try FileMetadata.readDescriptor(input) == metadata else { throw SyncError("源文件身份变化。") }
            if op.action == .syncMetadata {
                let output = openat(parent.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                guard output >= 0 else { throw SafeDirectory.posix() }
                defer { close(output) }
                guard try FileMetadata.readDescriptor(output) == op.destination else { throw SyncError("目标已变化。") }
                try preserveTime(metadata.modificationTime, fd: output)
                record.skipped += 1
                return "内容相同，已校准修改时间（未传输）"
            }
            let temporary = ".swiftsync-tmp-\(UUID().uuidString)"
            defer { unlinkat(parent.fd, temporary, 0) }
            var cloned = false
            if useClone { cloned = cloneOperation(input, parent.fd, temporary) }
            if !cloned {
                // A failed clone can leave a partial name on some filesystems.
                unlinkat(parent.fd, temporary, 0)
                let output = openat(parent.fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard output >= 0 else { throw SafeDirectory.posix() }
                defer { close(output) }
                if copyBuffer.isEmpty { copyBuffer = [UInt8](repeating: 0, count: 1_048_576) }
                // Avoid evicting the user's working set during large fallback transfers.
                _ = fcntl(input, F_NOCACHE, 1); _ = fcntl(output, F_NOCACHE, 1)
                var copied: Int64 = 0
                while true {
                    try Task.checkCancellation()
                    let readCount = read(input, &copyBuffer, copyBuffer.count)
                    if readCount == 0 { break }
                    if readCount < 0 { if errno == EINTR { continue }; throw SafeDirectory.posix() }
                    var offset = 0
                    while offset < readCount {
                        try Task.checkCancellation()
                        let written = copyBuffer.withUnsafeBytes { bytes in write(output, bytes.baseAddress!.advanced(by: offset), readCount - offset) }
                        if written < 0 { if errno == EINTR { continue }; throw SafeDirectory.posix() }
                        guard written > 0 else { throw SyncError("写入没有进展。") }
                        offset += written
                    }
                    copied += Int64(readCount); copyProgress(copied)
                }
                var sourceStat = stat()
                guard fstat(input, &sourceStat) == 0, fchmod(output, sourceStat.st_mode & 0o777) == 0 else { throw SafeDirectory.posix() }
            }
            let output = openat(parent.fd, temporary, O_RDONLY | O_NOFOLLOW)
            guard output >= 0 else { throw SafeDirectory.posix() }
            defer { close(output) }
            try preserveTime(metadata.modificationTime, fd: output)
            guard fsync(output) == 0 else { throw SafeDirectory.posix() }
            try Task.checkCancellation()
            guard try FileMetadata.readDescriptor(input) == metadata,
                  try sourceParent.metadata(sourceName) == metadata,
                  try parent.metadata(name) == op.destination else { throw SyncError("复制期间文件变化，未替换目标。") }
            let renamed = op.action == .add
                ? renameatx_np(parent.fd, temporary, parent.fd, name, UInt32(RENAME_EXCL))
                : renameat(parent.fd, temporary, parent.fd, name)
            guard renamed == 0 else { throw SafeDirectory.posix() }
            if cloned { record.apfsClonedCount += 1 }
            record.bytesTransferred += metadata.size
            count(op.action, into: &record)
            return cloned ? "APFS 写时复制 · 原子替换" : "流式复制 · 原子替换"
        case .delete, .pruneDirectory:
            guard rule.deletePolicy != .never else { record.skipped += 1; return "只增改不删除" }
            if let (sp, sn) = try sourceParent(source, op.relativePath), try sp.metadata(sn) != nil {
                throw SyncError("源路径已重新出现，已取消删除。")
            }
            if op.action == .pruneDirectory {
                // rmdir is atomic and refuses nonempty directories, including excluded/protected children.
                if unlinkat(parent.fd, name, AT_REMOVEDIR) == 0 { return "已清理空目录" }
                if errno == ENOTEMPTY || errno == EEXIST { record.skipped += 1; return "保留含受保护内容的目录" }
                throw SafeDirectory.posix()
            }
            if rule.deletePolicy == .archive {
                let archivePath = ".SwiftSync_Trash/\(archiveDay)/\(op.relativePath)"
                let (archiveParent, archiveName) = try target.parent(of: archivePath, create: true)
                let finalName = try archiveParent.metadata(archiveName) == nil ? archiveName : archiveName + "." + UUID().uuidString
                guard renameatx_np(parent.fd, name, archiveParent.fd, finalName, UInt32(RENAME_EXCL)) == 0 else {
                    throw SafeDirectory.posix()
                }
            } else {
                let url = targetURL.appendingPathComponent(op.relativePath)
                let actualParent = try SafeDirectory.root(url.deletingLastPathComponent(), create: false)
                guard try FileMetadata.readDescriptor(parent.fd).sameIdentity(as: FileMetadata.readDescriptor(actualParent.fd)),
                      try FileMetadata.read(url) == current else { throw SyncError("删除路径变化，未操作。") }
                _ = try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            record.deleted += 1
            return rule.deletePolicy == .archive ? "已移入归档" : "已移到 macOS 废纸篓"
        case .skip: return op.reason
        }
    }

    private func sourceParent(_ source: SafeDirectory, _ path: String) throws -> (SafeDirectory, String)? {
        do { return try source.parent(of: path, create: false) }
        catch let error as POSIXError where error.code == .ENOENT { return nil }
    }
    private func preserveTime(_ date: Date, fd: Int32) throws {
        let seconds = floor(date.timeIntervalSince1970)
        let time = timespec(tv_sec: Int(seconds), tv_nsec: Int((date.timeIntervalSince1970 - seconds) * 1_000_000_000))
        var times = [time, time]
        guard futimens(fd, &times) == 0 else { throw SafeDirectory.posix() }
    }
    private func event(_ op: PlannedOperation, message: String, isError: Bool = false) -> SyncFileEvent {
        SyncFileEvent(relativePath: op.relativePath, action: op.action, message: message, isError: isError)
    }
    private func count(_ action: SyncAction, into record: inout SyncRunRecord) {
        switch action {
        case .add: record.added += 1
        case .update: record.updated += 1
        case .delete: record.deleted += 1
        case .skip, .syncMetadata: record.skipped += 1
        case .pruneDirectory, .createDirectory: break
        }
    }
}
