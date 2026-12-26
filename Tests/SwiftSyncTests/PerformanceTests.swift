import XCTest
import Combine
@testable import SwiftSyncCore

final class PerformanceTests: FolderTestCase {
    @MainActor
    func testSynthetic3200FileBenchmark() async throws {
        for index in 0..<3_200 { try write("group\(index % 8)/file\(index).txt", "synthetic benchmark content") }
        let iterations = min(5, max(1, Int(ProcessInfo.processInfo.environment["SWIFTSYNC_PERFORMANCE_ITERATIONS"] ?? "1") ?? 1))
        for iteration in 1...iterations {
            try FileManager.default.removeItem(at: target)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let store = ConfigStore(directory: root.appendingPathComponent("store-\(iteration)"))
            var config = AppConfig(); var r = rule(.archive)
            r.watchFSEvents = false; r.reconcileIntervalMinutes = 0; r.stabilityDelaySeconds = 0
            config.rules = [r]; try store.saveConfig(config)
            let engine = SyncCoordinator(store: store)
            await engine.waitUntilReady()
            for mode in ["clone", "unchanged"] {
                var progressUpdates = 0
                var coordinatorPublications = 0
                let allChanges = engine.objectWillChange.sink { coordinatorPublications += 1 }
                let subscription = engine.progressState(for: r.id).$progress.sink { value in
                    if value != nil { progressUpdates += 1 }
                }
                defer { subscription.cancel(); allChanges.cancel() }
                var maximumMainGap: TimeInterval = 0
                let heartbeat = Task { @MainActor in
                    var previous = ProcessInfo.processInfo.systemUptime
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
                        let now = ProcessInfo.processInfo.systemUptime
                        maximumMainGap = max(maximumMainGap, now - previous)
                        previous = now
                    }
                }
                let start = Date()
                engine.sync(r.id)
                while engine.isBusy { try await Task.sleep(for: .milliseconds(5)) }
                let elapsed = Date().timeIntervalSince(start)
                heartbeat.cancel(); await heartbeat.value
                XCTAssertEqual(engine.history.first?.status, .succeeded, "\(engine.history.first?.events.last?.message ?? "No record")")
                XCTAssertEqual(engine.history.first?.added, mode == "clone" ? 3_200 : 0)
                XCTAssertEqual(engine.history.first?.apfsClonedCount, mode == "clone" ? 3_200 : 0)
                if mode == "unchanged" { XCTAssertEqual(engine.history.first?.skipped, 3_200) }
                XCTAssertEqual(try store.loadSnapshot(ruleID: r.id)?.fileCount, 3_200)
                // Allow slower CI disks without weakening the rate bound; this Mac normally needs <30 ticks.
                XCTAssertLessThanOrEqual(progressUpdates, max(30, Int(ceil(elapsed / 0.125)) + 4))
                XCTAssertLessThanOrEqual(coordinatorPublications, 10)
                XCTAssertLessThan(elapsed, 15)
                print("SWIFTSYNC_BENCHMARK iteration=\(iteration) mode=\(mode) files=3200 elapsed=\(String(format: "%.4f", elapsed)) mainProgressUpdates=\(progressUpdates) coordinatorPublications=\(coordinatorPublications) maxMainGapMs=\(String(format: "%.2f", maximumMainGap * 1000))")
            }
        }
    }
}
