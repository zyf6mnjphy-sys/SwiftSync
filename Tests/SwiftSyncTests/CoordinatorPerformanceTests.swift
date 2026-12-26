import XCTest
import Combine
@testable import SwiftSyncCore

final class CoordinatorPerformanceTests: FolderTestCase {
    @MainActor
    private func waitFor(_ condition: () -> Bool, timeout: Double = 10) async throws {
        let until = Date().addingTimeInterval(timeout)
        while !condition() && Date() < until { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "Timed out waiting for background work")
    }

    @MainActor
    func testSlowBootstrapKeepsMainActorResponsiveAndRestoresQueuedTrigger() async throws {
        try write("a")
        let entered = LockedValues<Bool>(), release = DispatchSemaphore(value: 0)
        let store = ConfigStore(directory: root.appendingPathComponent("store"), accessObserver: { access in
            if access == .loadHistory {
                entered.append(Thread.isMainThread)
                _ = release.wait(timeout: .now() + 5)
            }
        })
        var config = AppConfig(); let r = rule(); config.rules = [r]; try store.saveConfig(config)
        let engine = SyncCoordinator(store: store)
        defer { release.signal() }
        engine.sync(r.id)
        try await waitFor { !entered.snapshot.isEmpty }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(engine.isLoading); XCTAssertEqual(entered.snapshot, [false])
        release.signal(); await engine.waitUntilReady(); try await waitFor { !engine.isBusy }
        XCTAssertTrue(exists("a")); XCTAssertEqual(engine.history.first?.status, .succeeded)
    }

    @MainActor
    func testAllStateHistoryIOIsOffMainIncludingBootstrapPreviewAndFailure() async throws {
        try write("a")
        let accesses = LockedValues<(ConfigStore.Access, Bool)>()
        let store = ConfigStore(directory: root.appendingPathComponent("store"), accessObserver: {
            accesses.append(($0, Thread.isMainThread))
        })
        var config = AppConfig(); let r = rule(.archive); config.rules = [r]; try store.saveConfig(config)
        let engine = SyncCoordinator(store: store); await engine.waitUntilReady()
        var recentChanges = 0, stateChanges = 0
        let recent = engine.$recentEvents.dropFirst().sink { _ in recentChanges += 1 }
        engine.onChange = { stateChanges += 1 }
        defer { recent.cancel() }
        engine.sync(r.id); try await waitFor { !engine.isBusy }
        engine.preview(r.id); try await waitFor { !engine.isBusy }
        try FileManager.default.removeItem(at: source)
        engine.sync(r.id); try await waitFor { !engine.isBusy }
        let backgroundAccesses = accesses.snapshot.filter { $0.0 != .saveConfig }
        XCTAssertFalse(backgroundAccesses.isEmpty)
        XCTAssertTrue(backgroundAccesses.allSatisfy { !$0.1 }, "State/history must not read, encode or write on the UI thread")
        XCTAssertEqual(accesses.snapshot.filter { $0.0 == .decodeHistory }.count, 1)
        XCTAssertEqual(accesses.snapshot.filter { $0.0 == .appendHistory }.count, 3)
        XCTAssertEqual(recentChanges, 3); XCTAssertEqual(stateChanges, 6)
        XCTAssertEqual(engine.history.first?.status, .failed)
        XCTAssertEqual(engine.recentEvents.map(\.id), Array(engine.history.prefix(4)).map(\.id))
    }

    @MainActor
    func testSlowHistoryWriteDoesNotBlockPauseOrMainActor() async throws {
        try write("a")
        let entered = LockedValues<Bool>(), release = DispatchSemaphore(value: 0)
        let store = ConfigStore(directory: root.appendingPathComponent("store"), accessObserver: { access in
            if access == .writeHistory {
                entered.append(Thread.isMainThread)
                _ = release.wait(timeout: .now() + 5)
            }
        })
        var config = AppConfig(); let r = rule(.archive); config.rules = [r]; try store.saveConfig(config)
        let engine = SyncCoordinator(store: store); await engine.waitUntilReady()
        engine.sync(r.id)
        defer { release.signal() }
        try await waitFor { !entered.snapshot.isEmpty }
        XCTAssertEqual(entered.snapshot, [false])
        XCTAssertTrue(engine.isBusy)
        let pauseStarted = Date()
        engine.togglePause()
        XCTAssertTrue(engine.config.globalPaused)
        XCTAssertLessThan(Date().timeIntervalSince(pauseStarted), 0.2, "Config changes must not wait behind the history lock")
        // This continuation can execute while the utility worker is deliberately stalled in IO.
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(engine.isBusy)
        release.signal(); try await waitFor { !engine.isBusy }
    }

    @MainActor
    func testProgressDoesNotPublishCoordinatorOrRebuildRecentActivity() async throws {
        for index in 0..<400 { try write("file\(index)") }
        let planner = SyncPlanner(inspector: { url in
            if url.lastPathComponent.hasPrefix("file") { Thread.sleep(forTimeInterval: 0.001) }
            return try FileMetadata.read(url)
        })
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        var config = AppConfig(); let r = rule(.archive); config.rules = [r]; try store.saveConfig(config)
        let engine = SyncCoordinator(store: store, planner: planner); await engine.waitUntilReady()
        var ticks = 0, publications = 0, recentChanges = 0, transitions = 0
        var samples: [SyncProgress] = []
        let progress = engine.progressState(for: r.id).$progress.compactMap { $0 }.sink { samples.append($0); ticks += 1 }
        let all = engine.objectWillChange.sink { publications += 1 }
        let recent = engine.$recentEvents.dropFirst().sink { _ in recentChanges += 1 }
        engine.onChange = { transitions += 1 }
        defer { progress.cancel(); all.cancel(); recent.cancel() }
        engine.sync(r.id); try await waitFor { !engine.isBusy }
        XCTAssertGreaterThan(ticks, 3); XCTAssertLessThanOrEqual(ticks, 30)
        XCTAssertLessThanOrEqual(publications, 10)
        XCTAssertEqual(recentChanges, 1); XCTAssertEqual(transitions, 2)
        XCTAssertEqual(samples.first?.phase, .scanning); XCTAssertEqual(samples.last?.phase, .saving)
        XCTAssertTrue(samples.contains { $0.phase == .scanning && $0.scannedFiles > 0 })
        let finished = ticks
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertEqual(ticks, finished); XCTAssertNil(engine.progressState(for: r.id).progress)
    }

    @MainActor
    func testCancelHasNoStaleProgressOrMainThreadPersistence() async throws {
        for index in 0..<400 { try write("file\(index)") }
        let planner = SyncPlanner(inspector: { url in
            Thread.sleep(forTimeInterval: 0.001); return try FileMetadata.read(url)
        })
        let accesses = LockedValues<Bool>()
        let store = ConfigStore(directory: root.appendingPathComponent("store"), accessObserver: { access in
            if access == .appendHistory || access == .saveSnapshot { accesses.append(Thread.isMainThread) }
        })
        var config = AppConfig(); let r = rule(); config.rules = [r]; try store.saveConfig(config)
        let engine = SyncCoordinator(store: store, planner: planner); await engine.waitUntilReady()
        var ticks = 0
        let subscription = engine.progressState(for: r.id).$progress.compactMap { $0 }.sink { _ in ticks += 1 }
        defer { subscription.cancel() }
        engine.preview(r.id); try await waitFor { ticks >= 2 }
        engine.cancel(r.id); try await waitFor { !engine.isBusy }
        XCTAssertEqual(engine.history.first?.status, .cancelled); XCTAssertEqual(engine.history.first?.dryRun, true)
        XCTAssertEqual(accesses.snapshot, [false])
        let count = ticks
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertEqual(ticks, count)
    }

    @MainActor
    func testConcurrentRulesKeepNewestHistoryAndRecentSummaries() async throws {
        try write("a")
        let secondSource = root.appendingPathComponent("second-source")
        try write("b", in: secondSource)
        let store = ConfigStore(directory: root.appendingPathComponent("store"))
        var config = AppConfig(); let a = rule(.archive)
        let b = SyncRule(name: "Second", sourcePath: secondSource.path, destinationPath: root.appendingPathComponent("second-target").path)
        config.rules = [a, b]; try store.saveConfig(config)
        let engine = SyncCoordinator(store: store); await engine.waitUntilReady()
        engine.syncAll(); try await waitFor { !engine.isBusy }
        XCTAssertEqual(engine.history.count, 2)
        XCTAssertEqual(Set(engine.history.map(\.ruleID)), [a.id, b.id])
        XCTAssertEqual(engine.recentEvents.map(\.id), engine.history.map(\.id))
        XCTAssertTrue(engine.history.allSatisfy { $0.status == .succeeded })
    }
}
