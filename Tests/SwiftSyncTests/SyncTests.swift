import XCTest
import Foundation
import Darwin
@testable import SwiftSyncCore

class FolderTestCase: XCTestCase {
    var root: URL!
    var source: URL { root.appendingPathComponent("source") }
    var target: URL { root.appendingPathComponent("target") }
    let oldTime = Date(timeIntervalSince1970: 1_700_000_000)
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftSyncTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        root = RuleValidator.canonicalURL(root.path)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func write(_ path: String, _ text: String = "content", in directory: URL? = nil, date: Date? = nil) throws {
        let url = (directory ?? source).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date ?? oldTime], ofItemAtPath: url.path)
    }
    func rule(_ policy: DeletePolicy = .trash) -> SyncRule {
        SyncRule(name: "Test", sourcePath: source.path, destinationPath: target.path, deletePolicy: policy)
    }
    func plan(_ rule: SyncRule? = nil) throws -> SyncPlan { try SyncPlanner().plan(rule: rule ?? self.rule()) }
    func exists(_ path: String, in directory: URL? = nil) -> Bool {
        FileManager.default.fileExists(atPath: (directory ?? target).appendingPathComponent(path).path)
    }
    func text(_ path: String, in directory: URL? = nil) throws -> String {
        try String(contentsOf: (directory ?? target).appendingPathComponent(path), encoding: .utf8)
    }
}

final class RuleValidatorTests: FolderTestCase {
    func testRejectsIdenticalPaths() { var r = rule(); r.destinationPath = r.sourcePath; XCTAssertThrowsError(try RuleValidator.validate(r)) }
    func testRejectsNestedTarget() { var r = rule(); r.destinationPath = source.appendingPathComponent("child").path; XCTAssertThrowsError(try RuleValidator.validate(r)) }
    func testRejectsNestedSource() { var r = rule(); r.sourcePath = target.appendingPathComponent("child").path; XCTAssertThrowsError(try RuleValidator.validate(r)) }
    func testRejectsRootAndEmptyPaths() {
        for bad in ["", "   ", "/"] { var r = rule(); r.sourcePath = bad; XCTAssertThrowsError(try RuleValidator.validate(r)) }
    }
    func testResolvesSymlinkAndMissingChild() throws {
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        var r = rule(); r.destinationPath = link.appendingPathComponent("not-created").path
        XCTAssertThrowsError(try RuleValidator.validate(r))
        r.destinationPath = link.path; XCTAssertThrowsError(try RuleValidator.validate(r))
    }
    func testRejectsOverlappingEnabledDestinations() {
        let a = rule(); var b = rule(); b.id = UUID(); b.destinationPath = target.appendingPathComponent("nested").path
        XCTAssertThrowsError(try RuleValidator.validate(a, among: [a, b]))
        b.enabled = false; XCTAssertNoThrow(try RuleValidator.validate(a, among: [a, b]))
    }
    func testAllowsSiblingFolderNames() { var r = rule(); r.destinationPath = source.path + "-other"; XCTAssertNoThrow(try RuleValidator.validate(r)) }
    func testRejectsCrossRuleLoop() {
        let a = rule(); var b = rule(); b.id = UUID(); b.sourcePath = target.path; b.destinationPath = source.path
        XCTAssertThrowsError(try RuleValidator.validate(a, among: [b]))
    }
    func testRejectsInvalidThresholdAndInterval() {
        var r = rule(); r.massDeleteThresholdPercent = 0; XCTAssertThrowsError(try RuleValidator.validate(r))
        r = rule(); r.reconcileIntervalMinutes = 1; XCTAssertThrowsError(try RuleValidator.validate(r))
        r = rule(); r.stabilityDelaySeconds = .nan; XCTAssertThrowsError(try RuleValidator.validate(r))
    }
}

final class IgnoreMatcherTests: XCTestCase {
    func testBuiltInsInAnyDirectory() {
        let matcher = IgnoreMatcher()
        for path in [".DS_Store", "a/.nutstore.db", ".symlinks/x", "~$sheet.xlsx", "a/.swiftsync-tmp-123",
                     "Icon\r", "._hello", "b/test.part", "b/test.download/x", ".SwiftSync_Trash/2026/a", ".Trash/x", ".shortcut-targets-by-id/x"] {
            XCTAssertTrue(matcher.matches(path), path)
        }
        XCTAssertFalse(matcher.matches("normal.txt")); XCTAssertFalse(matcher.matches("音乐/song.mp3"))
    }
    func testCustomGlobsAndDirectoryPatterns() {
        let matcher = IgnoreMatcher(patterns: ["*.dmg", "Mac软件安装包", "node_modules", "music/**/*.tmp", "folder/file?.txt"])
        for path in ["app.dmg", "a/app.dmg", "Mac软件安装包/x", "a/node_modules/index.js", "music/a/b/c.tmp", "music/c.tmp", "folder/file1.txt"] {
            XCTAssertTrue(matcher.matches(path), path)
        }
        XCTAssertFalse(matcher.matches("folder/file12.txt")); XCTAssertFalse(matcher.matches("music/a.mp3"))
    }
    func testRegexCharactersAreLiteral() {
        XCTAssertTrue(IgnoreMatcher(patterns: ["foo[1].txt"]).matches("foo[1].txt"))
        XCTAssertFalse(IgnoreMatcher(patterns: ["foo[1].txt"]).matches("foo1.txt"))
    }
}

final class PlannerTests: FolderTestCase {
    func testAddSizeUpdateAndDelete() throws {
        try write("new"); try write("changed", "long"); try write("changed", "x", in: target); try write("orphan", in: target)
        let p = try plan()
        XCTAssertTrue(p.operations.contains { $0.relativePath == "new" && $0.action == .add })
        XCTAssertTrue(p.operations.contains { $0.relativePath == "changed" && $0.action == .update })
        XCTAssertEqual(p.plannedDeletes.map(\.relativePath), ["orphan"]); XCTAssertFalse(p.massDeleteGuardTripped)
    }
    func testHashEqualOnlySyncsMtime() throws {
        try write("same", "identical"); try write("same", "identical", in: target, date: oldTime.addingTimeInterval(-10))
        let p = try plan(); XCTAssertEqual(p.operations.first?.action, .syncMetadata); XCTAssertEqual(p.transferBytes, 0)
    }
    func testHashDifferenceUpdatesSameSize() throws {
        try write("same", "aaaa"); try write("same", "bbbb", in: target, date: oldTime.addingTimeInterval(-10))
        XCTAssertEqual(try plan().operations.first?.action, .update)
    }
    func testHashCanBeDisabled() throws {
        try write("same"); try write("same", in: target, date: oldTime.addingTimeInterval(-10))
        var r = rule(); r.verifyHashOnSameSizeDiffMtime = false
        XCTAssertEqual(try plan(r).operations.first?.action, .update)
    }
    func testTwoSecondToleranceSkips() throws {
        try write("same"); try write("same", in: target, date: oldTime.addingTimeInterval(-2))
        XCTAssertEqual(try plan().operations.first?.action, .skip)
    }
    func testUnstableNewAndUpdatedFilesRetryWithoutOverwrite() throws {
        try write("new", date: Date()); try write("update", "new content", date: Date()); try write("update", "old", in: target)
        let p = try plan(); XCTAssertTrue(p.needsFollowUpRetry)
        XCTAssertTrue(p.operations.allSatisfy { $0.action == .skip })
        XCTAssertEqual(SyncExecutor().execute(p).added, 0); XCTAssertEqual(try text("update"), "old")
    }
    func testEmptySourceTripsEvenForOneFile() throws {
        try write("valuable", in: target)
        let p = try plan(); XCTAssertTrue(p.massDeleteGuardTripped); XCTAssertNotNil(p.guardExplanation)
        let result = SyncExecutor().execute(p)
        XCTAssertEqual(result.status, .massDeleteBlocked); XCTAssertTrue(exists("valuable"))
    }
    func testThresholdAtBoundaryAndPreviousSnapshotBaseline() throws {
        for n in 0..<7 { try write("keep\(n)"); try write("keep\(n)", in: target) }
        for n in 0..<3 { try write("extra\(n)", in: target) }
        var r = rule(); r.massDeleteMinFiles = 3
        XCTAssertTrue(try plan(r).massDeleteGuardTripped)
        var files: [String: FileMetadata] = [:]
        for n in 0..<20 { files["file\(n)"] = try FileMetadata.read(target.appendingPathComponent("extra0")) }
        let snapshot = RuleSnapshot(ruleID: r.id, sourcePath: source.path, destinationPath: target.path, syncedFiles: files)
        XCTAssertFalse(try SyncPlanner().plan(rule: r, snapshot: snapshot).massDeleteGuardTripped)
    }
    func testDefaultTenFileThreshold() throws {
        try write("keep")
        for n in 0..<10 { try write("extra\(n)", in: target) }
        XCTAssertTrue(try plan().massDeleteGuardTripped)
    }
    func testNeverDoesNotPlanDeletesOrPrunes() throws {
        try write("x/y", in: target)
        let p = try plan(rule(.never)); XCTAssertFalse(p.massDeleteGuardTripped)
        XCTAssertTrue(p.operations.allSatisfy { $0.action == .skip })
    }
    func testPlaceholderSourceIsProtectedAndNotRead() throws {
        try write("cloud", ""); try write("cloud", "valuable", in: target)
        let planner = SyncPlanner(inspector: { url in
            var meta = try FileMetadata.read(url)
            if url.lastPathComponent == "cloud" { meta.flags |= UInt32(SF_DATALESS) }
            return meta
        })
        let p = try planner.plan(rule: rule())
        XCTAssertTrue(p.operations.contains { $0.relativePath == "cloud" && $0.reason.contains("skippedPlaceholder") })
        XCTAssertTrue(p.plannedDeletes.isEmpty); XCTAssertEqual(SyncExecutor().execute(p).updated, 0)
        XCTAssertEqual(try text("cloud"), "valuable")
    }
    func testDatalessDirectoryProtectsWholeSubtree() throws {
        try FileManager.default.createDirectory(at: source.appendingPathComponent("cloud"), withIntermediateDirectories: true)
        try write("cloud/valuable", in: target)
        let path = source.appendingPathComponent("cloud").path
        let planner = SyncPlanner(inspector: { url in
            var meta = try FileMetadata.read(url); if url.path == path { meta.flags |= UInt32(SF_DATALESS) }; return meta
        })
        XCTAssertTrue(try planner.plan(rule: rule()).plannedDeletes.isEmpty)
    }
    func testSymlinkLoopAndExternalSourceAreNotFollowed() throws {
        try write("linked/valuable", in: target)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("linked"), withDestinationURL: root)
        let p = try plan(); XCTAssertTrue(p.plannedDeletes.isEmpty)
        XCTAssertTrue(p.operations.contains { $0.relativePath == "linked" && $0.action == .skip })
    }
    func testDestinationSymlinkDoesNotReceiveWrites() throws {
        try write("linked/new")
        let outside = root.appendingPathComponent("outside"); try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: target.appendingPathComponent("linked"), withDestinationURL: outside)
        let p = try plan(); XCTAssertTrue(p.operations.allSatisfy { $0.action == .skip })
        XCTAssertEqual(SyncExecutor().execute(p).status, .succeeded); XCTAssertFalse(exists("new", in: outside))
    }
    func testMissingSourceFailsClosed() throws {
        try write("valuable", in: target); try FileManager.default.removeItem(at: source)
        XCTAssertThrowsError(try plan()); XCTAssertTrue(exists("valuable"))
    }
    func testReadErrorFailsClosed() throws {
        try write("unreadable"); try write("valuable", in: target)
        let planner = SyncPlanner(inspector: { url in
            if url.lastPathComponent == "unreadable" { throw POSIXError(.EACCES) }; return try FileMetadata.read(url)
        })
        XCTAssertThrowsError(try planner.plan(rule: rule())); XCTAssertTrue(exists("valuable"))
    }
    func testExcludedSubtreeIsPreservedOnBothSides() throws {
        try write("keep"); try write("node_modules/x", in: target); try write(".SwiftSync_Trash/old/x", in: target)
        var r = rule(); r.excludePatterns = ["node_modules"]
        let p = try plan(r); XCTAssertFalse(p.operations.contains { $0.relativePath.contains("node_modules") || $0.relativePath.contains("SwiftSync_Trash") })
    }
}

final class ExecutorTests: FolderTestCase {
    func testRealAPFSCloneAndMtime() throws {
        try write("nested/a", "clone me")
        let result = SyncExecutor().execute(try plan())
        XCTAssertEqual(result.status, .succeeded, "\(result.events)")
        XCTAssertEqual(result.apfsClonedCount, 1, "APFS test volume must support clonefile")
        XCTAssertEqual(try text("nested/a"), "clone me")
        XCTAssertEqual(try FileMetadata.read(target.appendingPathComponent("nested/a")).modificationTime.timeIntervalSince1970, oldTime.timeIntervalSince1970, accuracy: 0.001)
    }
    func testStreamingFallbackAndAtomicReplace() throws {
        try write("a", "replacement"); try write("a", "old", in: target)
        let oldInode = try FileMetadata.read(target.appendingPathComponent("a")).inode
        let result = SyncExecutor().execute(try plan(), useAPFSClone: false)
        XCTAssertEqual(result.status, .succeeded); XCTAssertEqual(result.apfsClonedCount, 0); XCTAssertEqual(result.updated, 1)
        XCTAssertNotEqual(try FileMetadata.read(target.appendingPathComponent("a")).inode, oldInode)
        XCTAssertEqual(try text("a"), "replacement"); XCTAssertEqual(result.bytesTransferred, 11)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: target.path).contains { $0.hasPrefix(".swiftsync-tmp-") })
    }
    func testCloneFailureAutomaticallyFallsBackToStreaming() throws {
        try write("a", "fallback")
        let executor = SyncExecutor(cloneOperation: { _, _, _ in false })
        let result = executor.execute(try plan(), useAPFSClone: true)
        XCTAssertEqual(result.status, .succeeded); XCTAssertEqual(result.apfsClonedCount, 0)
        XCTAssertEqual(result.bytesTransferred, 8); XCTAssertEqual(try text("a"), "fallback")
    }
    func testIdenticalContentAdjustsMtimeWithoutTransfer() throws {
        try write("a"); try write("a", in: target, date: oldTime.addingTimeInterval(-10))
        let inode = try FileMetadata.read(target.appendingPathComponent("a")).inode
        let result = SyncExecutor().execute(try plan())
        XCTAssertEqual(result.bytesTransferred, 0); XCTAssertEqual(result.skipped, 1)
        let metadata = try FileMetadata.read(target.appendingPathComponent("a"))
        XCTAssertEqual(metadata.inode, inode); XCTAssertEqual(metadata.modificationTime, oldTime)
    }
    func testReadOnlySourceCopiesAndPreservesPermissionsInBothModes() throws {
        for useClone in [true, false] {
            let name = useClone ? "readonly-clone" : "readonly-stream"
            try write(name)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: source.appendingPathComponent(name).path)
            let result = SyncExecutor().execute(try plan(), useAPFSClone: useClone)
            XCTAssertEqual(result.status, .succeeded, "\(result.events)")
            XCTAssertEqual(try text(name), "content")
            let permissions = try FileManager.default.attributesOfItem(atPath: target.appendingPathComponent(name).path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(permissions?.intValue, 0o444)
        }
    }
    func testReadOnlyDestinationCanAdjustMatchingContentMtime() throws {
        try write("readonly"); try write("readonly", in: target, date: oldTime.addingTimeInterval(-10))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: target.appendingPathComponent("readonly").path)
        let result = SyncExecutor().execute(try plan())
        XCTAssertEqual(result.status, .succeeded); XCTAssertEqual(result.bytesTransferred, 0)
        XCTAssertEqual(try FileMetadata.read(target.appendingPathComponent("readonly")).modificationTime, oldTime)
    }
    func testArchiveDeletionAndEmptyDirectoryCleanup() throws {
        try write("keep"); try write("old/deeper/removed", "recover", in: target)
        let result = SyncExecutor().execute(try plan(rule(.archive)))
        XCTAssertEqual(result.status, .succeeded, "\(result.events)"); XCTAssertEqual(result.deleted, 1)
        XCTAssertFalse(exists("old")); XCTAssertTrue(exists(".SwiftSync_Trash"))
        let files = FileManager.default.enumerator(at: target.appendingPathComponent(".SwiftSync_Trash"), includingPropertiesForKeys: nil)!
        let archived = files.compactMap { $0 as? URL }.first { $0.lastPathComponent == "removed" }
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(archived)), "recover")
    }
    func testArchiveCollisionNeverOverwritesRecoveryFile() throws {
        try write("keep"); try write("old", "first", in: target)
        XCTAssertEqual(SyncExecutor().execute(try plan(rule(.archive))).deleted, 1)
        try write("old", "second", in: target)
        XCTAssertEqual(SyncExecutor().execute(try plan(rule(.archive))).deleted, 1)
        let files = FileManager.default.enumerator(at: target.appendingPathComponent(".SwiftSync_Trash"), includingPropertiesForKeys: nil)!
        let payloads = files.compactMap { $0 as? URL }.compactMap { try? String(contentsOf: $0) }
        XCTAssertTrue(payloads.contains("first")); XCTAssertTrue(payloads.contains("second"))
    }
    func testTrashPolicyUsesRealMacOSTrash() throws {
        try write("keep")
        let filename = "SwiftSync-trash-test-\(UUID().uuidString).txt"
        try write(filename, "recoverable", in: target)
        let trash = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: target, create: false)
        let recovered = trash.appendingPathComponent(filename)
        defer { try? FileManager.default.removeItem(at: recovered) }
        let result = SyncExecutor().execute(try plan())
        XCTAssertEqual(result.status, .succeeded, "\(result.events)"); XCTAssertEqual(result.deleted, 1)
        XCTAssertFalse(exists(filename)); XCTAssertEqual(try String(contentsOf: recovered), "recoverable")
    }
    func testNeverLeavesExtrasAndEmptyDirectories() throws {
        try write("keep"); try write("old/file", in: target)
        let result = SyncExecutor().execute(try plan(rule(.never)))
        XCTAssertEqual(result.deleted, 0); XCTAssertTrue(exists("old/file"))
    }
    func testGuardApprovalMustMatchExactPlan() throws {
        try write("old", in: target)
        let p = try plan(rule(.archive))
        XCTAssertEqual(SyncExecutor().execute(p, approvedPlanID: UUID()).status, .massDeleteBlocked)
        XCTAssertTrue(exists("old"))
        XCTAssertEqual(SyncExecutor().execute(p, approvedPlanID: p.id).status, .succeeded)
        XCTAssertFalse(exists("old")); XCTAssertTrue(exists(".SwiftSync_Trash"))
    }
    func testDryRunDoesNotCreateDestinationOrMutate() throws {
        try write("a"); try FileManager.default.removeItem(at: target)
        let result = SyncExecutor().execute(try plan(), dryRun: true)
        XCTAssertEqual(result.added, 1); XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }
    func testStaleSourceAndTargetArePreserved() throws {
        try write("a", "new"); try write("a", "old-old", in: target)
        let p = try plan(); try write("a", "changed while reviewing")
        XCTAssertEqual(SyncExecutor().execute(p).status, .failed); XCTAssertEqual(try text("a"), "old-old")
        let next = try plan(); try write("a", "target edited", in: target)
        XCTAssertEqual(SyncExecutor().execute(next).status, .failed); XCTAssertEqual(try text("a"), "target edited")
    }
    func testSourceReappearingCancelsDeletion() throws {
        try write("keep"); try write("old", in: target); let p = try plan(rule(.archive)); try write("old", "restored")
        XCTAssertEqual(SyncExecutor().execute(p).status, .failed); XCTAssertTrue(exists("old"))
    }
    func testDestinationParentSwappedToSymlinkAfterPlanIsRejected() throws {
        try write("dir/a"); try write("dir/a", "old-long", in: target); let p = try plan()
        try FileManager.default.removeItem(at: target.appendingPathComponent("dir"))
        let outside = root.appendingPathComponent("outside"); try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: target.appendingPathComponent("dir"), withDestinationURL: outside)
        XCTAssertEqual(SyncExecutor().execute(p).status, .failed); XCTAssertFalse(exists("a", in: outside))
    }
    func testNonemptyIgnoredDirectoriesAndRootAreNeverRemoved() throws {
        try write("keep"); try write("old/.DS_Store", in: target); try write(".SwiftSync_Trash/a", in: target)
        let result = SyncExecutor().execute(try plan(rule(.archive)))
        XCTAssertEqual(result.status, .succeeded); XCTAssertTrue(exists("old/.DS_Store")); XCTAssertTrue(exists(".SwiftSync_Trash/a"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }
    func testCancellationIsCooperativeAndLeavesTargetUntouched() async throws {
        try write("a"); let p = try plan()
        let task = Task.detached { () -> SyncRunRecord in
            try? await Task.sleep(for: .seconds(1))
            return SyncExecutor().execute(p, useAPFSClone: false)
        }
        task.cancel(); let result = await task.value
        XCTAssertEqual(result.status, .cancelled); XCTAssertFalse(exists("a"))
    }
    func testStreamingCancellationRemovesTempAndDoesNotRunLaterDeletes() async throws {
        let url = source.appendingPathComponent("large")
        try Data(repeating: 42, count: 4 * 1_048_576).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: oldTime], ofItemAtPath: url.path)
        try write("large", "original", in: target); try write("orphan", in: target)
        let p = try plan(rule(.archive))
        let task = Task.detached {
            SyncExecutor().execute(p, useAPFSClone: false, progressInterval: 0) { progress in
                if progress.bytesProcessed > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let result = await task.value
        XCTAssertEqual(result.status, .cancelled); XCTAssertEqual(try text("large"), "original"); XCTAssertTrue(exists("orphan"))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: target.path).contains { $0.hasPrefix(".swiftsync-tmp-") })
    }
    func testStreamingDestinationOnlyChangesAfterWholeFileIsReady() throws {
        let url = source.appendingPathComponent("large")
        try Data(repeating: 65, count: 3 * 1_048_576).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: oldTime], ofItemAtPath: url.path)
        try write("large", "old", in: target)
        let destination = target.appendingPathComponent("large")
        let result = SyncExecutor().execute(try plan(), useAPFSClone: false, progressInterval: 0) { progress in
            if progress.completedItems == 0 {
                XCTAssertEqual(try? String(contentsOf: destination), "old")
            }
        }
        XCTAssertEqual(result.status, .succeeded)
        XCTAssertEqual(try Data(contentsOf: destination).count, 3 * 1_048_576)
    }
    func testArchiveSymlinkIsRejectedWithoutMovingDeletedFile() throws {
        try write("keep"); try write("old", in: target)
        let outside = root.appendingPathComponent("outside"); try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: target.appendingPathComponent(".SwiftSync_Trash"), withDestinationURL: outside)
        let result = SyncExecutor().execute(try plan(rule(.archive)))
        XCTAssertEqual(result.status, .failed); XCTAssertTrue(exists("old"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }
    func testProgressCompletesWithByteCount() throws {
        try write("a", "abc")
        let box = ProgressBox()
        let result = SyncExecutor().execute(try plan(), progress: { box.set($0) })
        XCTAssertEqual(result.status, .succeeded)
        XCTAssertEqual(box.value?.completedItems, box.value?.totalItems); XCTAssertEqual(box.value?.bytesProcessed, 3)
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock(); private var stored: SyncProgress?
    var value: SyncProgress? { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ value: SyncProgress) { lock.lock(); stored = value; lock.unlock() }
}

final class PersistenceAndDiscoveryTests: FolderTestCase {
    func testConfigSnapshotAndHistoryRoundTrip() throws {
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        XCTAssertEqual(try store.loadConfig(), AppConfig())
        var config = AppConfig(); config.rules = [rule(.archive)]; config.joinToolHub = true; config.globalPaused = true
        try store.saveConfig(config); XCTAssertEqual(try store.loadConfig(), config)
        try write("a", date: oldTime.addingTimeInterval(0.123))
        let snapshot = RuleSnapshot(ruleID: config.rules[0].id, sourcePath: source.path, destinationPath: target.path,
                                    syncedFiles: ["a": try FileMetadata.read(source.appendingPathComponent("a"))], updatedAt: oldTime)
        try store.saveSnapshot(snapshot); XCTAssertEqual(try store.loadSnapshot(ruleID: snapshot.ruleID), snapshot)
        var record = SyncRunRecord(rule: config.rules[0], dryRun: true); record.status = .massDeleteBlocked
        record.log(SyncFileEvent(relativePath: "a", action: .delete, message: "test"))
        try store.appendHistory(record); XCTAssertEqual(try store.loadHistory().first?.status, .massDeleteBlocked)
    }
    func testHistoryAndPerRunLogAreCapped() throws {
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        for _ in 0..<105 { try store.appendHistory(SyncRunRecord(rule: rule(), dryRun: true)) }
        XCTAssertEqual(try store.loadHistory().count, 100)
        var run = SyncRunRecord(rule: rule(), dryRun: false)
        for n in 0..<2_005 { run.log(SyncFileEvent(relativePath: "\(n)", action: .skip, message: "test")) }
        XCTAssertEqual(run.events.count, 2_000); XCTAssertEqual(run.omittedEventCount, 5)
    }
    func testCorruptConfigurationIsNotSilentlyReset() throws {
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        try store.saveConfig(AppConfig()); try Data("bad".utf8).write(to: store.directory.appendingPathComponent("config.json"))
        XCTAssertThrowsError(try store.loadConfig())
    }
    func testDynamicDiscoveryResolvesAndDeduplicatesSymlinks() throws {
        let home = root.appendingPathComponent("home")
        let drive = home.appendingPathComponent("Library/CloudStorage/GoogleDrive-test/My Drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Nutstore Files"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("我的云端硬盘"), withDestinationURL: drive)
        let detector = CloudFolderDetector(home: home)
        XCTAssertEqual(detector.googleDriveFolders().count, 1)
        let suggestion = try XCTUnwrap(detector.suggestedRule())
        XCTAssertEqual(suggestion.destinationPath, drive.appendingPathComponent("坚果云同步").path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: suggestion.destinationPath))
    }
    func testNoSuggestionWithoutBothClouds() { XCTAssertNil(CloudFolderDetector(home: root).suggestedRule()) }
}
