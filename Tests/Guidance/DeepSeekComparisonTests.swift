import XCTest
@testable import ViewFinder

@MainActor
final class DeepSeekComparisonTests: XCTestCase {
    private let fakeKey = "test-only-placeholder"
    private let task = UUID()

    private func example(at time: Double = 100, configuration: UInt64 = 4, zoom: Double = 1,
                         x: CGFloat = 0.5, count: Int = 3, newTask: Bool = false) throws -> DeepSeekSnapshot {
        let subject = CGRect(x: x - 0.08, y: 0.42, width: 0.16, height: 0.16)
        let options = FramingOption.options(for: subject).sorted(by: { $0.target.x < $1.target.x })
        let frame = DeepSeekSnapshot(task: newTask ? UUID() : task, intent: 1, configuration: configuration,
                                     orientation: 90, zoom: zoom, viewport: CGSize(width: 300, height: 400),
                                     visible: CGRect(x: 0, y: 0, width: 1, height: 1), time: time,
                                     subject: subject, options: Array(options.prefix(count)))
        return try XCTUnwrap(frame)
    }

    private func settle(_ comparison: DeepSeekComparison) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while comparison.isComparing {
            guard ContinuousClock.now < deadline else { XCTFail("比较未完成"); return }
            await Task.yield()
        }
    }

    func testRealCropGeometryAndAnonymousRequest() async throws {
        let frame = try example()
        XCTAssertEqual(frame.targets, [.left, .center, .right])
        XCTAssertEqual(frame.candidates.map(\.anchorX), [33, 50, 67])
        XCTAssertEqual(frame.candidates.map(\.areaKept), [56, 64, 56])
        XCTAssertGreaterThan(frame.candidates[0].right, frame.candidates[0].left)
        let packet = DeepSeekPayload(preference: .rightSpace, candidates: frame.candidates)
        let request = try DeepSeekClient.request(packet, key: fakeKey)
        XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(fakeKey)")
        let body = try XCTUnwrap(request.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        for forbidden in [fakeKey, frame.task.uuidString, "image_url", "subjectID", "latitude", "location", "intent"] {
            XCTAssertFalse(text.contains(forbidden))
        }
        let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(envelope["model"] as? String, "deepseek-flash")
        let messages = try XCTUnwrap(envelope["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 2)
        let content = try XCTUnwrap(messages.last?["content"])
        let values = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
        XCTAssertEqual(Set(values.keys), ["preference", "candidates"])
        XCTAssertEqual(values["preference"] as? String, "rightSpace")
        let candidates = try XCTUnwrap(values["candidates"] as? [[String: Any]])
        XCTAssertEqual(candidates.count, 3)
        for item in candidates {
            XCTAssertEqual(Set(item.keys), ["id", "anchorX", "left", "right", "top", "bottom", "areaKept"])
        }
        XCTAssertThrowsError(try DeepSeekClient.request(packet, key: fakeKey + "\r\n"))
        XCTAssertThrowsError(try DeepSeekClient.request(.init(preference: .context, candidates: []), key: fakeKey))
    }

    func testRejectsForeignLabelsExtraControlsTruncationAndInvalidReplies() async throws {
        let packet = DeepSeekPayload(preference: .context, candidates: try example(count: 2).candidates)
        func choose(_ text: String, finish: String = "stop", count: Int = 1) throws -> Int? {
            let entry: [String: Any] = ["finish_reason": finish, "message": ["content": text]]
            let body = try JSONSerialization.data(withJSONObject: ["choices": Array(repeating: entry, count: count)])
            return try DeepSeekClient.selection(body, in: packet)
        }
        let value = #"{"choice":"B"}"#
        XCTAssertEqual(try choose(value), 1)
        XCTAssertNil(try choose(#"{"choice":"abstain"}"#))
        XCTAssertThrowsError(try choose(value, finish: "length"))
        XCTAssertThrowsError(try choose(value, count: 2))
        for text in ["", "  ", #"{"choice":"C"}"#, #"{"choice":"A","choice":"B"}"#,
                     #"{"choice":"A","zoom":2}"#, #"{"choice":"A"}{}"#, String(repeating: " ", count: 257) + value] {
            XCTAssertThrowsError(try choose(text))
        }
    }

    func testNoAutomaticRequestAndOnlyOneExplicitAttempt() async throws {
        let planner = FramingPlanner(now: { 100 }, hasCapacity: { true })
        var calls = 0
        let comparison = DeepSeekComparison(now: { 100 }) { payload, _ in
            calls += 1
            XCTAssertEqual(payload.preference, .rightSpace)
            return 0
        }
        let frame = try example()
        comparison.present(frame)
        comparison.refresh()
        comparison.confirm(try example(zoom: 2), preference: .balance, key: fakeKey, planner: planner)
        comparison.confirm(frame, preference: .balance, key: "", planner: planner)
        await Task.yield()
        XCTAssertEqual(calls, 0)
        for _ in 0..<2 {
            comparison.confirm(frame, preference: .rightSpace, key: fakeKey, planner: planner)
        }
        await settle(comparison)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(comparison.suggestion, .left)
        comparison.update(try example(x: 0.6))
        XCTAssertNil(comparison.suggestion)
        comparison.present(frame)
        comparison.confirm(frame, preference: .context, key: fakeKey, planner: planner)
        await settle(comparison)
        XCTAssertNil(comparison.suggestion)
        XCTAssertEqual(calls, 1)
    }

    func testDropOldOrUnavailableSnapshotsAndRejectRestoredState() async throws {
        let frame = try example()
        let changed: [DeepSeekSnapshot?] = try [nil, example(zoom: 2), example(configuration: 9), example(count: 2),
                                               example(newTask: true), example(x: 0.65)]
        for change in changed {
            let planner = FramingPlanner(now: { 100 }, hasCapacity: { true })
            weak var owner: DeepSeekComparison?
            var completed = false
            let comparison = DeepSeekComparison(now: { 100 }) { _, _ in
                owner?.update(change)
                owner?.update(frame)
                completed = true
                return 0
            }
            owner = comparison
            comparison.present(frame)
            comparison.confirm(frame, preference: .context, key: fakeKey, planner: planner)
            await settle(comparison)
            XCTAssertTrue(completed)
            XCTAssertNil(comparison.suggestion)
        }
        XCTAssertFalse(frame.matches(try example(at: 105), now: 105))
        XCTAssertFalse(frame.matches(try example(at: 100.2), now: 100.41))
        XCTAssertTrue(frame.matches(try example(at: 104.99), now: 104.99))
    }

    func testFailureAndThermalLimitRespectRollingBudgetAcrossTasks() async throws {
        var now = 100.0
        var available = true
        let planner = FramingPlanner(now: { now }, hasCapacity: { available })
        var calls = 0
        let comparison = DeepSeekComparison(now: { now }) { _, _ in
            calls += 1
            throw DeepSeekClient.Failure.throttled
        }
        for (time, capacity, expected) in [(100.0, false, 0), (100, true, 1), (100, true, 2), (100, true, 3),
                                           (159.99, true, 3), (160, true, 4)] {
            now = time
            available = capacity
            let frame = try example(at: now, newTask: true)
            comparison.present(frame)
            comparison.confirm(frame, preference: .balance, key: fakeKey, planner: planner)
            await settle(comparison)
            XCTAssertEqual(calls, expected)
            XCTAssertNil(comparison.suggestion)
        }
    }
}
