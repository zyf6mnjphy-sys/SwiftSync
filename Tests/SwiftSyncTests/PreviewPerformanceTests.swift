import XCTest
@testable import SwiftSyncCore

final class PreviewPerformanceTests: FolderTestCase {
    func testTenThousandRowPreviewFiltersAndPagesWithoutTruncatingReview() throws {
        try write("fixture")
        let base = try plan()
        let actions = SyncAction.allCases
        let operations = (0..<10_000).map { index in
            PlannedOperation(relativePath: "file\(index)", action: actions[index % actions.count], reason: "Synthetic",
                             source: base.operations.first?.source, destination: nil)
        }
        let plan = SyncPlan(id: UUID(), rule: base.rule, createdAt: Date(), sourceRoot: base.sourceRoot,
                            destinationRoot: base.destinationRoot, sourceFiles: [:], operations: operations,
                            massDeleteGuardTripped: false, guardExplanation: nil, needsFollowUpRetry: false)
        let preview = PreviewSnapshot(plan: plan)
        XCTAssertEqual(preview.count(.all), 10_000); XCTAssertEqual(preview.pageCount(.all), 50)
        for filter in PreviewFilter.allCases {
            let expected = operations.filter { operation in
                switch filter {
                case .all: return true
                case .added: return [.add, .createDirectory].contains(operation.action)
                case .updated: return [.update, .syncMetadata].contains(operation.action)
                case .deleted: return [.delete, .pruneDirectory].contains(operation.action)
                case .skipped: return operation.action == .skip
                }
            }
            XCTAssertEqual(preview.count(filter), expected.count)
            var actual: [PlannedOperation] = []
            for page in 0..<preview.pageCount(filter) {
                let rows = preview.page(filter, number: page)
                XCTAssertLessThanOrEqual(rows.count, 200); actual += rows
            }
            XCTAssertEqual(actual, expected)
            XCTAssertEqual(preview.page(filter, number: .min), preview.page(filter, number: 0))
            XCTAssertEqual(preview.page(filter, number: .max), preview.page(filter, number: preview.pageCount(filter) - 1))
        }
        XCTAssertEqual(preview.deletionCount, operations.filter { $0.action == .delete }.count)
        XCTAssertEqual(preview.transferBytes, plan.transferBytes)
    }

    func testPlannerReportsBoundedScanProgressWithFinalCount() throws {
        for index in 0..<1_000 { try write("file\(index)"); try write("file\(index)", in: target) }
        let progress = LockedValues<SyncProgress>()
        _ = try SyncPlanner().plan(rule: rule(), progress: { progress.append($0) })
        XCTAssertEqual(progress.snapshot.first?.scannedFiles, 0)
        XCTAssertEqual(progress.snapshot.last?.scannedFiles, 2_000)
        XCTAssertTrue(progress.snapshot.allSatisfy { $0.phase == .scanning })
        XCTAssertLessThanOrEqual(progress.snapshot.count, 20)
    }

    func testHistoryCacheDecodesOnceAndPersistsOneWritePerAppend() throws {
        let directory = root.appendingPathComponent("store")
        try ConfigStore(directory: directory).appendHistory(SyncRunRecord(rule: rule(), dryRun: true))
        let accesses = LockedValues<ConfigStore.Access>()
        let store = ConfigStore(directory: directory, accessObserver: { accesses.append($0) })
        _ = try store.loadHistory()
        for _ in 0..<20 {
            let update = try store.appendHistory(SyncRunRecord(rule: rule(), dryRun: true))
            XCTAssertEqual(update.recentEvents.map(\.id), Array(update.records.prefix(4)).map(\.id))
            _ = try store.loadHistory()
        }
        XCTAssertEqual(accesses.snapshot.filter { $0 == .decodeHistory }.count, 1)
        XCTAssertEqual(accesses.snapshot.filter { $0 == .writeHistory }.count, 20)
        XCTAssertEqual(try ConfigStore(directory: directory).loadHistory().map(\.id), try store.loadHistory().map(\.id))
    }
}
