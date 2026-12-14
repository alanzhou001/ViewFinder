#if DEBUG
import XCTest
@testable import ViewFinder

@MainActor
final class SceneComparisonTests: XCTestCase {
    private typealias Snapshot = SceneComparison.Snapshot
    private typealias Reply = SceneComparison.Reply

    private func sample(at time: TimeInterval = 100, count: Int = 2) -> Snapshot {
        Snapshot(taskID: UUID(), sceneVersion: 1, intentVersion: 2, configurationID: 3,
                 rotationAngle: 90, zoomFactor: 1, mode: .explore, isPhoto: true, enabled: true,
                 locked: false, preference: .preserveRoof,
                 candidates: (0..<count).map { _ in .init(id: UUID(), revision: 1, sampledAt: time) })
    }

    private func waitForReply(_ comparison: SceneComparison) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while comparison.isComparing {
            guard ContinuousClock.now < deadline else { XCTFail("模拟候选比较未完成"); return }
            await Task.yield()
        }
    }

    func testOnlyReviewedOrderAndSingleApprovalCanStartAMock() async throws {
        var calls = 0
        let comparison = SceneComparison(now: { 100 }) { labels, preference in
            calls += 1
            XCTAssertEqual(labels, ["A", "B"])
            XCTAssertEqual(preference, .preserveRoof)
            return [.init(finishReason: "stop", content: " \n{ \"choice\" : \"B\" }\t")]
        }
        let snapshot = sample()
        var reordered = snapshot
        reordered.candidates.reverse()
        comparison.update(snapshot)
        XCTAssertNil(comparison.authorizeOnce(for: reordered))
        let old = try XCTUnwrap(comparison.authorizeOnce(for: snapshot))
        comparison.update(reordered)
        comparison.update(snapshot)
        comparison.compare(old)
        XCTAssertFalse(comparison.isComparing)
        let approved = try XCTUnwrap(comparison.authorizeOnce(for: snapshot))
        XCTAssertEqual(calls, 0)
        comparison.compare(approved)
        comparison.compare(approved)
        await waitForReply(comparison)
        XCTAssertEqual(comparison.suggestion, snapshot.candidates[1])
        comparison.update(reordered)
        XCTAssertNil(comparison.suggestion)
        comparison.compare(approved)
        XCTAssertNil(comparison.authorizeOnce(for: reordered))
        XCTAssertFalse(comparison.isComparing)
        XCTAssertEqual(calls, 1)
    }

    func testRejectsIneligibleOrAmbiguousSnapshotsBeforeCallingProvider() async {
        let comparison = SceneComparison(now: { 100 }) { _, _ in XCTFail("不应发起比较"); return [] }
        var duplicate = sample()
        duplicate.candidates[1] = duplicate.candidates[0]
        var invalid = [sample(count: 1), sample(count: 4), duplicate, sample(at: 95), sample(at: 101),
                       sample(at: .nan), sample(at: -.infinity)]
        let changes: [(inout Snapshot) -> Void] = [
            { $0.mode = .quick }, { $0.mode = .guide }, { $0.isPhoto = false }, { $0.enabled = false },
            { $0.locked = true }, { $0.zoomFactor = 0 }, { $0.zoomFactor = .infinity },
            { $0.rotationAngle = .nan }
        ]
        for change in changes {
            var snapshot = sample()
            change(&snapshot)
            invalid.append(snapshot)
        }
        for snapshot in invalid {
            comparison.update(snapshot)
            XCTAssertNil(comparison.authorizeOnce(for: snapshot))
        }
    }

    func testStrictChoiceGrammarAndVariableWhitelist() async throws {
        let a = Reply(finishReason: "stop", content: #"{"choice":"A"}"#)
        let c = Reply(finishReason: "stop", content: #"{"choice":"C"}"#)
        let invalid: [String?] = [
            nil, "", " ", "A", #"{"choice":"abstain"}"#, #"{"choice":"D"}"#,
            #"{"choice":"B","choice":"A"}"#, #"{"choice":"A","zoom":2}"#,
            #"{"choice":{"choice":"A"}}"#, #"{"choice":" A"}"#, #"{"choice":"A"}{}"#,
            #"{"choice":"A""#, #"{"choice":"A B"}"#, String(repeating: " ", count: 256) + #"{"choice":"A"}"#
        ]
        var cases: [([Reply], Int, Int?)] = [([a], 2, 0), ([c], 3, 2), ([c], 2, nil),
            ([], 2, nil), ([a, a], 2, nil), ([Reply(finishReason: "length", content: a.content)], 2, nil)]
        for value in invalid { cases.append(([Reply(finishReason: "stop", content: value)], 2, nil)) }
        for (replies, count, expected) in cases {
            let comparison = SceneComparison(now: { 100 }) { _, _ in replies }
            let snapshot = sample(count: count)
            comparison.update(snapshot)
            comparison.compare(try XCTUnwrap(comparison.authorizeOnce(for: snapshot)))
            await waitForReply(comparison)
            XCTAssertEqual(comparison.suggestion, expected.map { snapshot.candidates[$0] })
        }
    }

    func testChangedThenRestoredSnapshotCannotReviveLateChoice() async throws {
        let changes: [(inout Snapshot) -> Void] = [
            { $0.taskID = UUID() }, { $0.sceneVersion += 1 }, { $0.configurationID += 1 },
            { $0.intentVersion += 1 }, { $0.rotationAngle = 0 }, { $0.zoomFactor = 2 },
            { $0.mode = .guide }, { $0.locked = true }, { $0.enabled = false }, { $0.isPhoto = false },
            { $0.preference = .leaveSky }, { $0.candidates.reverse() },
            { $0.candidates[0] = .init(id: UUID(), revision: 1, sampledAt: 100) },
            { $0.candidates[0] = .init(id: $0.candidates[0].id, revision: 2, sampledAt: 100) }
        ]
        for change in changes {
            let original = sample()
            var changed = original
            change(&changed)
            weak var owner: SceneComparison?
            let comparison = SceneComparison(now: { 100 }) { _, _ in
                owner?.update(changed)
                owner?.update(original)
                return [.init(finishReason: "stop", content: #"{"choice":"A"}"#)]
            }
            owner = comparison
            comparison.update(original)
            comparison.compare(try XCTUnwrap(comparison.authorizeOnce(for: original)))
            await waitForReply(comparison)
            XCTAssertNil(comparison.suggestion)
        }
    }

    func testOldestObservationControlsStartReplyAndDisplayLifetime() async throws {
        for delay in [4.999, 5, 5.001] {
            var time = 100.0
            var calls = 0
            let comparison = SceneComparison(now: { time }) { _, _ in
                calls += 1
                time = 96 + delay
                return [.init(finishReason: "stop", content: #"{"choice":"B"}"#)]
            }
            var snapshot = sample()
            snapshot.candidates[0] = .init(id: UUID(), revision: 1, sampledAt: 96)
            comparison.update(snapshot)
            let approval = try XCTUnwrap(comparison.authorizeOnce(for: snapshot))
            if delay > 5 { time = 101 }
            comparison.compare(approval)
            await waitForReply(comparison)
            XCTAssertEqual(calls, delay > 5 ? 0 : 1)
            XCTAssertEqual(comparison.suggestion, delay < 5 ? snapshot.candidates[1] : nil)
            time = 101
            XCTAssertNil(comparison.suggestion)
        }
    }

    func testWatchdogRevokesApprovalEvenWhenMockIgnoresCancellation() async throws {
        var pending: CheckedContinuation<[Reply], Never>?
        let comparison = SceneComparison(now: { 100 }) { _, _ in
            await withCheckedContinuation { pending = $0 }
        }
        let first = sample(at: 95.1)
        comparison.update(first)
        comparison.compare(try XCTUnwrap(comparison.authorizeOnce(for: first)))
        await waitForReply(comparison)
        let next = sample()
        comparison.update(next)
        XCTAssertNil(comparison.authorizeOnce(for: next))
        let reply = try XCTUnwrap(pending)
        reply.resume(returning: [.init(finishReason: "stop", content: #"{"choice":"A"}"#)])
        let deadline = ContinuousClock.now + .seconds(2)
        while comparison.authorizeOnce(for: next) == nil {
            guard ContinuousClock.now < deadline else { XCTFail("旧比较仍占用请求槽"); return }
            await Task.yield()
        }
        XCTAssertNil(comparison.suggestion)
    }

    func testFailuresAreNotRetriedAndConsumeRollingBudget() async throws {
        var time = 100.0
        var calls = 0
        let comparison = SceneComparison(now: { time }) { _, _ in
            calls += 1
            throw CancellationError()
        }
        for (instant, expected) in [(100.0, 1), (100, 2), (100, 3), (159.99, 3), (160, 4)] {
            time = instant
            let snapshot = sample(at: time)
            comparison.update(snapshot)
            comparison.compare(try XCTUnwrap(comparison.authorizeOnce(for: snapshot)))
            await waitForReply(comparison)
            XCTAssertNil(comparison.suggestion)
            XCTAssertEqual(calls, expected)
            comparison.cancel()
        }
    }
}
#endif
