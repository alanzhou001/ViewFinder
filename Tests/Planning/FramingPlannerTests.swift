import XCTest
@testable import ViewFinder

private struct FixedRanker: FramingRanker {
    var isAvailable = true
    var reply = FramingTarget.left.rawValue

    func choose(intent: String, targets: [FramingTarget]) async throws -> String { reply }
}

/// Simulate a backend that ignores cancellation until its reply is ready.
private actor HeldRanker: FramingRanker {
    nonisolated let isAvailable = true
    private var continuations = [CheckedContinuation<String, Never>]()
    private(set) var calls = [String]()
    private(set) var peak = 0

    func choose(intent: String, targets: [FramingTarget]) async throws -> String {
        await withCheckedContinuation { reply in
            calls.append(intent)
            continuations.append(reply)
            peak = max(peak, continuations.count)
        }
    }

    func answer(_ target: FramingTarget) {
        guard !continuations.isEmpty else { XCTFail("没有待答复的请求"); return }
        continuations.removeFirst().resume(returning: target.rawValue)
    }
}

@MainActor
final class FramingPlannerTests: XCTestCase {
    private func sample(_ time: TimeInterval = 100) -> PlanningContext {
        PlanningContext(taskID: UUID(), subjectID: "A", intentVersion: 1, configurationID: 2,
                        mode: .guide, enabled: true, isRecording: false, locked: false,
                        targets: [.left, .center], sampledAt: time)
    }

    private func eventually(_ predicate: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await predicate()) {
            guard ContinuousClock.now < deadline else { XCTFail("等待规划状态超时"); return }
            await Task.yield()
        }
    }

    func testNoCallInQuickRecordingLockedDisabledOrInfeasible() async {
        let planner = FramingPlanner(ranker: FixedRanker(), now: { 100 }, hasCapacity: { true })
        let changes: [(inout PlanningContext) -> Void] = [
            { $0.mode = .quick }, { $0.isRecording = true }, { $0.locked = true },
            { $0.enabled = false }, { $0.subjectID = "" }, { $0.targets = [.left] },
            { $0.targets = [.left, .left] }, { $0.sampledAt = 101 }, { $0.sampledAt = 94 }
        ]
        for change in changes {
            var context = sample()
            change(&context)
            planner.request(context, intent: "留出右侧空间")
            XCTAssertFalse(planner.isPlanning)
        }
        planner.request(sample(), intent: "  ")
        planner.request(sample(), intent: String(repeating: "a", count: 1025))
        XCTAssertEqual(planner.requestCount, 0)
        XCTAssertNil(planner.suggestion)
    }

    func testUnavailableOrThermallyLimitedNeverFallsThrough() async {
        let disabled = FramingPlanner(ranker: FixedRanker(isAvailable: false), now: { 100 }, hasCapacity: { true })
        let hot = FramingPlanner(ranker: FixedRanker(), now: { 100 }, hasCapacity: { false })
        for planner in [disabled, hot] {
            planner.request(sample(), intent: "留出右侧空间")
            XCTAssertFalse(planner.isAvailable)
            XCTAssertFalse(planner.isPlanning)
            XCTAssertNil(planner.suggestion)
            XCTAssertEqual(planner.requestCount, 0)
        }
    }

    func testOnlyAnExactExistingIdentifierIsAccepted() async {
        for text in ["弃选", "右三分", "左三分，切换镜头", "无法确定", " 左三分", "左三分"] {
            let planner = FramingPlanner(ranker: FixedRanker(reply: text), now: { 100 }, hasCapacity: { true })
            planner.request(sample(), intent: "留出右侧空间")
            await eventually { !planner.isPlanning }
            XCTAssertEqual(planner.suggestion, text == "左三分" ? .left : nil)
            XCTAssertEqual(planner.requestCount, 1)
        }
    }

    func testChangesToVersionsLocksAndCandidatesDiscardLateReplies() async {
        let changes: [(inout PlanningContext) -> Void] = [
            { $0.taskID = UUID() }, { $0.subjectID = "B" }, { $0.intentVersion += 1 },
            { $0.configurationID += 1 }, { $0.spaceVersion += 1 }, { $0.enabled = false },
            { $0.locked = true }, { $0.isRecording = true }, { $0.mode = .quick },
            { $0.targets = [.center, .right] }
        ]
        for change in changes {
            let ranker = HeldRanker()
            let planner = FramingPlanner(ranker: ranker, now: { 100 }, hasCapacity: { true })
            var context = sample()
            planner.request(context, intent: "留出右侧空间")
            await eventually { await ranker.calls.count == 1 }
            change(&context)
            planner.update(context)
            XCTAssertFalse(planner.isPlanning)
            await ranker.answer(.left)
            await Task.yield()
            XCTAssertNil(planner.suggestion)
            XCTAssertNil(planner.message)
        }
    }

    func testSingleInFlightAndOnlyNewestPendingCanRun() async {
        let ranker = HeldRanker()
        let planner = FramingPlanner(ranker: ranker, now: { 100 }, hasCapacity: { true })
        planner.request(sample(), intent: "旧意图")
        await eventually { await ranker.calls.count == 1 }
        planner.request(sample(), intent: "被覆盖")
        planner.request(sample(), intent: "最新意图")
        XCTAssertEqual(planner.requestCount, 1)
        await ranker.answer(.left)
        await eventually { await ranker.calls.count == 2 }
        XCTAssertNil(planner.suggestion)
        await ranker.answer(.center)
        await eventually { !planner.isPlanning }
        let names = await ranker.calls
        let peak = await ranker.peak
        XCTAssertEqual(names, ["旧意图", "最新意图"])
        XCTAssertEqual(peak, 1)
        XCTAssertEqual(planner.suggestion, .center)
        planner.cancel()
        XCTAssertNil(planner.suggestion)
    }

    func testPerTaskAndRollingWindowBudgetAcrossModes() async {
        var time = 100.0
        let planner = FramingPlanner(ranker: FixedRanker(), now: { time }, hasCapacity: { true })
        var first = sample()
        planner.request(first, intent: "留白求平衡", automatic: true)
        await eventually { !planner.isPlanning }
        first.mode = .explore
        planner.request(first, intent: "留白求平衡", automatic: true)
        XCTAssertFalse(planner.isPlanning)
        XCTAssertEqual(planner.requestCount, 1)
        planner.request(first, intent: "再比较")
        await eventually { !planner.isPlanning }
        planner.cancel()
        planner.request(first, intent: "再比较")
        XCTAssertFalse(planner.isPlanning)
        XCTAssertEqual(planner.requestCount, 2)
        planner.request(sample(), intent: "另一个主体")
        await eventually { !planner.isPlanning }
        time = 159.999
        planner.request(sample(time), intent: "请求四")
        XCTAssertFalse(planner.isPlanning)
        XCTAssertEqual(planner.requestCount, 3)
        time = 160
        planner.request(sample(time), intent: "满一分钟")
        await eventually { !planner.isPlanning }
        XCTAssertEqual(planner.requestCount, 4)
    }

    func testDeadlinesStartAtSamplingAndDoNotAutoRetry() async {
        for (automatic, delay, accepted) in [(true, 0.3, true), (true, 1.5, false), (true, 3, false),
                                             (false, 3, true), (false, 5, false)] {
            var time = 100.2
            let ranker = HeldRanker()
            let planner = FramingPlanner(ranker: ranker, now: { time }, hasCapacity: { true })
            planner.request(sample(), intent: "留白求平衡", automatic: automatic)
            await eventually { await ranker.calls.count == 1 }
            time = 100 + delay
            await ranker.answer(.left)
            await eventually { !planner.isPlanning }
            XCTAssertEqual(planner.suggestion, accepted ? .left : nil)
            XCTAssertEqual(planner.requestCount, 1)
        }
    }

    func testWatchdogAbandonsUnresponsiveRequestWithoutBlockingNextShutter() async {
        let ranker = HeldRanker()
        let planner = FramingPlanner(ranker: ranker, now: { 101.3 }, hasCapacity: { true })
        planner.request(sample(), intent: "留白求平衡", automatic: true)
        await eventually { await ranker.calls.count == 1 }
        await eventually { !planner.isPlanning }
        XCTAssertNil(planner.suggestion)
        XCTAssertTrue(planner.message?.contains("过期") == true)
        planner.cancel()
        await ranker.answer(.left)
        await Task.yield()
        XCTAssertNil(planner.suggestion)
        XCTAssertNil(planner.message)
    }
}
