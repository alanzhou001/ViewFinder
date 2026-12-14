import XCTest
@testable import ViewFinder

final class CaptureMetricsTests: XCTestCase {
    private func sample(_ id: Int64, enabled: Bool = false, format: PhotoFormat = .jpeg) -> CaptureTiming {
        var state = CameraState()
        state.configurationID = 42
        state.iso = 320
        state.photoFormat = format
        state.lens = CameraLens(id: "secretLens", title: "secretDevice", isFront: false)
        let intent = CaptureIntent(task: UUID(), mode: .guide, target: .left, enabled: enabled, locked: true)
        var row = CaptureTiming(pressed: 1, intent: intent, state: state)
        row.requestID = id
        row.submitted = enabled ? 1.035 : 1.010
        row.returned = 1.040
        return row
    }

    func testOrderDuplicatesAndInvalidCallbacksPreserveFirstResult() {
        var log = CaptureMetrics()
        let first = sample(1)
        log.record(.attempt(first))
        log.record(.attempt(sample(2)))
        log.record(.attempt(sample(1)))
        log.record(.callback(99, 1.1))
        log.record(.callback(1, 0.1))
        log.record(.receipt(2, 1.3, .failed))
        log.record(.callback(1, 1.2))
        log.record(.callback(1, 1.4))
        log.record(.receipt(2, 1.5, .saved))
        XCTAssertEqual(log.records.count, 2)
        XCTAssertEqual(log.records[0].callback, 1.2)
        XCTAssertEqual(log.records[0].intent.task, first.intent.task)
        XCTAssertEqual(log.records[0].iso, 320)
        XCTAssertEqual(log.records[1].outcome, .failed)
        XCTAssertNil(log.records[1].callback)
        XCTAssertFalse(log.report.contains("secret"))
        XCTAssertFalse(log.report.contains(first.intent.task.uuidString))
    }

    func testNearestRankAndMatchingGroupsExcludeRejectedAttempts() {
        XCTAssertEqual(CaptureMetrics.p95((1...20).map(Double.init)), 19)
        XCTAssertNil(CaptureMetrics.p95([]))
        var log = CaptureMetrics()
        for i in 1...50 { log.record(.attempt(sample(Int64(i)))) }
        for i in 51...99 { log.record(.attempt(sample(Int64(i), enabled: true))) }
        log.record(.attempt(sample(100, enabled: true, format: .heic)))
        var rejected = sample(101, enabled: true)
        rejected.submitted = nil
        rejected.returned = nil
        log.record(.attempt(rejected))
        XCTAssertFalse(log.report.contains("P95 绝对差"))
        XCTAssertTrue(log.report.contains("未提交 1"))
        log.record(.attempt(sample(102, enabled: true)))
        XCTAssertTrue(log.report.contains("25.00 ms"))
    }

    func testHistoryIsBoundedAndLateReceiptCannotReinsertAnEvictedPhoto() {
        var log = CaptureMetrics()
        for i in 0...CaptureMetrics.capacity { log.record(.attempt(sample(Int64(i)))) }
        log.record(.receipt(0, 1.8, .saved))
        XCTAssertEqual(log.records.count, CaptureMetrics.capacity)
        XCTAssertEqual(log.records.first?.requestID, 1)
        XCTAssertTrue(log.records.allSatisfy { $0.receipt == nil })
    }
}
