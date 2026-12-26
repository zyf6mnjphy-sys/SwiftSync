import XCTest
import Foundation
import AppKit
@testable import SwiftSyncCore

final class CoordinatorTests: FolderTestCase {
    @MainActor
    private func makeCoordinator(watch: Bool = false, interval: Int = 0, stability: Double = 0) async throws -> (SyncCoordinator, ConfigStore, SyncRule) {
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        var config = AppConfig(); var r = rule(.archive)
        r.watchFSEvents = watch; r.reconcileIntervalMinutes = interval; r.stabilityDelaySeconds = stability
        config.rules = [r]; try store.saveConfig(config)
        let engine = SyncCoordinator(store: store)
        await engine.waitUntilReady()
        return (engine, store, r)
    }
    @MainActor
    private func waitFor(_ condition: () -> Bool, timeout: Double = 10) async throws {
        let until = Date().addingTimeInterval(timeout)
        while !condition() && Date() < until { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Timed out waiting for sync")
    }
    @MainActor
    func testTriggersCoalesceIntoOneSerialFollowUp() async throws {
        try write("a")
        let (engine, _, r) = try await makeCoordinator()
        engine.sync(r.id)
        for _ in 0..<20 { engine.sync(r.id) }
        try await waitFor { !engine.isBusy }
        XCTAssertEqual(engine.history.count, 2); XCTAssertTrue(engine.history.allSatisfy { $0.status == .succeeded })
        XCTAssertEqual(try text("a"), "content")
    }
    @MainActor
    func testMassDeletePauseSurvivesRestartAndRequiresReview() async throws {
        try write("valuable", in: target)
        let (engine, store, r) = try await makeCoordinator()
        engine.sync(r.id); try await waitFor { !engine.isBusy }
        XCTAssertTrue(engine.state(for: r.id).needsReview); XCTAssertTrue(exists("valuable"))
        let restored = SyncCoordinator(store: store)
        await restored.waitUntilReady()
        XCTAssertTrue(restored.state(for: r.id).needsReview)
        restored.sync(r.id); XCTAssertFalse(restored.isBusy)
        restored.preview(r.id); try await waitFor { !restored.isBusy }
        restored.confirmPreview(r.id); try await waitFor { !restored.isBusy }
        XCTAssertFalse(exists("valuable")); XCTAssertFalse(restored.state(for: r.id).needsReview)
        XCTAssertEqual(try store.loadSnapshot(ruleID: r.id)?.fileCount, 0)
    }
    @MainActor
    func testStaleApprovalRefreshesDiffWithoutDeletingAnything() async throws {
        try write("old", in: target)
        let (engine, _, r) = try await makeCoordinator()
        engine.preview(r.id); try await waitFor { !engine.isBusy }
        let original = engine.previews[r.id]?.id
        try write("another", in: target)
        engine.confirmPreview(r.id); try await waitFor { !engine.isBusy }
        XCTAssertTrue(exists("old")); XCTAssertTrue(exists("another"))
        XCTAssertNotEqual(engine.previews[r.id]?.id, original); XCTAssertNotNil(engine.errorMessage)
    }
    @MainActor
    func testCancellingPreviewPreservesBlockedStateAcrossRestart() async throws {
        try write("valuable", in: target)
        let (engine, store, r) = try await makeCoordinator()
        engine.sync(r.id); try await waitFor { !engine.isBusy }
        engine.preview(r.id); engine.cancel(r.id); try await waitFor { !engine.isBusy }
        XCTAssertEqual(engine.history.first?.status, .cancelled)
        XCTAssertEqual(engine.history.first?.dryRun, true)
        let restored = SyncCoordinator(store: store)
        await restored.waitUntilReady()
        XCTAssertTrue(restored.state(for: r.id).needsReview)
        XCTAssertTrue(exists("valuable"))
    }
    @MainActor
    func testGlobalPausePreventsManualAndScheduledRuns() async throws {
        try write("a")
        let (engine, _, r) = try await makeCoordinator(interval: 15)
        engine.togglePause(); engine.start(); defer { engine.stop() }
        engine.syncAll(); engine.sync(r.id); engine.reconcileIfDue(now: Date().addingTimeInterval(3600))
        XCTAssertFalse(engine.isBusy); XCTAssertFalse(exists("a"))
        engine.togglePause(); try await waitFor { !engine.isBusy }
        XCTAssertTrue(exists("a"))
    }
    @MainActor
    func testPeriodicReconcileAndWake() async throws {
        let (engine, _, _) = try await makeCoordinator(interval: 15)
        engine.start(); defer { engine.stop() }; try await waitFor { !engine.isBusy }
        try write("periodic")
        engine.reconcileIfDue(now: Date().addingTimeInterval(901)); try await waitFor { !engine.isBusy }
        XCTAssertTrue(exists("periodic"))
        try write("wake")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitFor { self.exists("wake") && !engine.isBusy }
    }
    @MainActor
    func testUnstableFileAutomaticallyRetries() async throws {
        try write("writing", date: Date())
        let (engine, _, _) = try await makeCoordinator(stability: 1)
        engine.start(); defer { engine.stop() }
        try await waitFor { !engine.isBusy }; XCTAssertFalse(exists("writing"))
        try await waitFor { self.exists("writing") && !engine.isBusy }
        XCTAssertGreaterThanOrEqual(engine.history.count, 2)
    }
    @MainActor
    func testFSEventsDetectsCreationAndDebounces() async throws {
        let (engine, _, _) = try await makeCoordinator(watch: true)
        engine.start(); defer { engine.stop() }; try await waitFor { !engine.isBusy }
        try write("event", "first"); try write("event", "final content")
        try await waitFor({ self.exists("event") && !engine.isBusy }, timeout: 12)
        XCTAssertEqual(try text("event"), "final content")
        XCTAssertEqual(engine.history.count, 2)
    }
    @MainActor
    func testScanFailureIsRecordedAndDoesNotDelete() async throws {
        try write("valuable", in: target)
        let (engine, _, r) = try await makeCoordinator()
        try FileManager.default.removeItem(at: source)
        engine.sync(r.id); try await waitFor { !engine.isBusy }
        XCTAssertEqual(engine.history.first?.status, .failed); XCTAssertTrue(exists("valuable"))
    }
    @MainActor
    func testEditorSaveDoesNotStartCopying() async throws {
        try write("a")
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        let engine = SyncCoordinator(store: store)
        await engine.waitUntilReady()
        try engine.saveRule(rule()); XCTAssertFalse(engine.isBusy); XCTAssertFalse(exists("a"))
    }
    @MainActor
    func testLoadedOverlappingRulesCannotRun() async throws {
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        var config = AppConfig(); let a = rule(); var b = rule(); b.id = UUID()
        config.rules = [a, b]; try store.saveConfig(config)
        let engine = SyncCoordinator(store: store)
        await engine.waitUntilReady()
        engine.syncAll(); try await waitFor { !engine.isBusy }; XCTAssertNotNil(engine.errorMessage)
    }
    @MainActor
    func testChangingFolderPairDoesNotCarryOldSnapshotPaths() async throws {
        try write("original")
        let (engine, store, original) = try await makeCoordinator()
        engine.sync(original.id); try await waitFor { !engine.isBusy }
        let newSource = root.appendingPathComponent("new-source")
        try write("new-file", in: newSource)
        var changed = original; changed.sourcePath = newSource.path
        changed.destinationPath = root.appendingPathComponent("new-target").path
        try engine.saveRule(changed)
        engine.sync(changed.id); try await waitFor { !engine.isBusy }
        let snapshot = try XCTUnwrap(store.loadSnapshot(ruleID: changed.id))
        XCTAssertEqual(Set(snapshot.syncedFiles.keys), ["new-file"])
        XCTAssertEqual(snapshot.fileCount, 1)
    }
    @MainActor
    func testCorruptConfigBlocksSavingAndAutomaticSync() async throws {
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        try store.saveConfig(AppConfig()); try Data("corrupt".utf8).write(to: store.directory.appendingPathComponent("config.json"))
        let engine = SyncCoordinator(store: store); await engine.waitUntilReady(); engine.start(); defer { engine.stop() }
        XCTAssertThrowsError(try engine.saveRule(rule())); XCTAssertNotNil(engine.errorMessage)
        XCTAssertEqual(try String(contentsOf: store.directory.appendingPathComponent("config.json")), "corrupt")
    }
}
