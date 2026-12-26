import XCTest
@testable import SwiftSyncCore

final class ProgressThrottlerTests: XCTestCase {
    func testRapid2000UpdateBurstPreservesFirstAndFinal() async throws {
        let values = LockedValues<Int>()
        let reporter = ProgressThrottler<Int> { values.append($0) }
        for index in 0..<2_000 { reporter.submit(index) }
        reporter.finish()
        XCTAssertEqual(values.snapshot.first, 0)
        XCTAssertEqual(values.snapshot.last, 1_999)
        XCTAssertLessThanOrEqual(values.snapshot.count, 20)
        let finishedCount = values.snapshot.count
        reporter.submit(2_000); reporter.finish()
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertEqual(values.snapshot.count, finishedCount, "A finished timer must never deliver stale progress")
    }

    func testConcurrentProducersUseOneLatestSlot() {
        let values = LockedValues<Int>()
        let reporter = ProgressThrottler<Int> { values.append($0) }
        reporter.submit(-1)
        DispatchQueue.concurrentPerform(iterations: 2_000) { reporter.submit($0) }
        reporter.submit(2_000); reporter.finish()
        XCTAssertEqual(values.snapshot.first, -1); XCTAssertEqual(values.snapshot.last, 2_000)
        XCTAssertLessThanOrEqual(values.snapshot.count, 20)
    }

    func testSustainedUpdatesRespect125msIntervalExceptFinalFlush() async throws {
        let samples = LockedValues<(Int, TimeInterval)>()
        let reporter = ProgressThrottler<Int>(interval: 0.001) { samples.append(($0, ProcessInfo.processInfo.systemUptime)) }
        for index in 0..<80 {
            reporter.submit(index)
            try await Task.sleep(for: .milliseconds(5))
        }
        reporter.finish()
        let values = samples.snapshot
        XCTAssertEqual(values.first?.0, 0); XCTAssertEqual(values.last?.0, 79)
        let elapsed = (values.last?.1 ?? 0) - (values.first?.1 ?? 0)
        XCTAssertLessThanOrEqual(values.count, Int(ceil(elapsed / 0.125)) + 2)
        for index in 1..<max(1, values.count - 1) {
            XCTAssertGreaterThanOrEqual(values[index].1 - values[index - 1].1, 0.120)
        }
    }

    func testCancelDiscardsPendingTickAndFutureUpdates() async throws {
        let values = LockedValues<Int>()
        let first = expectation(description: "first value")
        let reporter = ProgressThrottler<Int> { value in values.append(value); if value == 0 { first.fulfill() } }
        reporter.submit(0)
        await fulfillment(of: [first], timeout: 2)
        for index in 1..<2_000 { reporter.submit(index) }
        reporter.cancel()
        let count = values.snapshot.count
        reporter.submit(2_000); reporter.finish()
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertEqual(values.snapshot.count, count)
    }
}

final class LockedValues<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []
    var snapshot: [Value] { lock.lock(); defer { lock.unlock() }; return values }
    func append(_ value: Value) { lock.lock(); values.append(value); lock.unlock() }
}
