#if DEBUG
import XCTest
@testable import ViewFinder

final class SyntheticRunTests: XCTestCase {
    func testStraightAndDiagonalArriveWithoutStoppingAndUserStopFreezes() {
        for path in SyntheticFrame.Path.allCases {
            var run = SyntheticRun(path: path)
            run.tick()
            XCTAssertEqual(run.current.frame, 0)
            run.start()
            var transitions: [Int] = []
            for _ in 0..<(SyntheticFrame.end + 24) {
                let count = run.current.gates.count
                run.tick()
                if run.current.gates.count != count { transitions.append(run.current.frame) }
            }
            XCTAssertEqual(transitions, [49, 97, 145])
            XCTAssertEqual(run.phase, .playing)
            XCTAssertTrue(run.current.arrived)
            XCTAssertNil(run.current.projection)
            XCTAssertEqual(run.current.elapsed, 9)
            run.stop()
            run.tick()
            run.start()
            XCTAssertEqual(run.phase, .stopped)
            XCTAssertEqual(run.current.elapsed, 9)
            XCTAssertEqual(run.events.filter { $0.frame.arrived }.count, 2)
        }
    }

    func testSelectedSubjectStaysAtRightThirdWhileMovingLeft() throws {
        var run = SyntheticRun(path: .diagonal)
        XCTAssertFalse(run.current.gates.canShowSubject)
        run.apply(.select)
        let initial = run.current.yaw
        run.start()
        for _ in 0..<SyntheticFrame.end {
            run.tick()
            XCTAssertEqual(try XCTUnwrap(run.current.subjectX), 2.0 / 3, accuracy: 1e-10)
            XCTAssertTrue(run.current.gates.canShowSubject)
        }
        XCTAssertLessThan(run.current.position.x, 0)
        XCTAssertGreaterThan(run.current.yaw, initial)
    }

    func testPoseAndSubjectCanFailAndRecoverIndependently() {
        var run = SyntheticRun()
        run.apply(.select)
        run.start()
        run.apply(.cover)
        for _ in 0..<50 { run.tick() }
        XCTAssertEqual(run.current.gates.count, 1)
        XCTAssertFalse(run.current.gates.canShowSubject)
        XCTAssertNotNil(run.current.projection)
        run.apply(.pose)
        run.apply(.cover)
        XCTAssertTrue(run.current.gates.canShowSubject)
        XCTAssertNil(run.current.projection)
        for _ in 0..<60 { run.tick() }
        run.apply(.pose)
        XCTAssertNotNil(run.current.projection)
        XCTAssertEqual(run.current.gates.count, 1)
        for _ in 0..<100 { run.tick() }
        XCTAssertEqual(run.current.gates.count, 1, "Do not bridge gate 2 or accept gate 3 out of order")
        XCTAssertEqual(run.phase, .playing)
    }

    func testNewWorldCannotResumeOldRouteOrMutateStoppedHistory() {
        var run = SyntheticRun()
        run.start()
        run.apply(.resetWorld)
        run.apply(.pose)
        for _ in 0..<60 { run.tick() }
        XCTAssertFalse(run.current.versionMatches)
        XCTAssertNil(run.current.projection)
        XCTAssertEqual(run.current.gates.count, 0)
        run.stop()
        let events = run.events.count
        run.apply(.cover)
        run.apply(.pose)
        XCTAssertEqual(run.events.count, events)
        XCTAssertFalse(run.current.covered)
        XCTAssertEqual(run.phase, .stopped)
        XCTAssertNotEqual(SyntheticRun().current.world, run.current.world)
    }

    func testPauseAdvancesOnlyBeatAndScrubbingRestoresEventStates() {
        var run = SyntheticRun(path: .diagonal)
        run.start()
        for _ in 0..<24 { run.tick() }
        let before = run.current
        run.apply(.step)
        for _ in 0..<72 { run.tick() }
        XCTAssertEqual(run.current.position, before.position)
        XCTAssertEqual(run.current.gates.count, 0)
        XCTAssertNotEqual(run.current.projection?.beat, before.projection?.beat)
        run.apply(.step)
        run.apply(.select)
        for _ in 0..<48 { run.tick() }
        XCTAssertEqual(run.current.gates.count, 1)
        run.stop()
        run.seek(to: 60)
        XCTAssertTrue(run.current.paused)
        XCTAssertEqual(run.current.position, before.position)
        XCTAssertFalse(run.current.selected)
        run.seek(to: 120)
        XCTAssertEqual(run.current.gates.count, 0)
        XCTAssertTrue(run.current.gates.canShowSubject)
        run.seek(to: 121)
        XCTAssertEqual(run.current.gates.count, 1)
        run.seek(to: .max)
        XCTAssertEqual(run.current.frame, 144)
        run.seek(to: -1)
        XCTAssertEqual(run.current.frame, 0)
        XCTAssertEqual(run.length, 144)
    }

    func testEveryScrubbedFrameMatchesVisibilityMotionAndGateState() {
        var run = SyntheticRun(path: .diagonal)
        run.start()
        var history = [SyntheticFrame]()
        let inputs: [Int: SyntheticFrame.Action] = [
            1: .select, 8: .cover, 34: .pose, 38: .cover, 44: .pose, 54: .step, 71: .step,
            88: .cover, 130: .cover, 141: .pose, 149: .pose, 161: .resetWorld
        ]
        for index in 0...220 {
            if index > 0 { run.tick() }
            if let input = inputs[index] { run.apply(input) }
            history.append(run.current)
        }
        run.stop()
        for original in history.reversed() {
            run.seek(to: original.frame)
            XCTAssertEqual(run.current.gates.count, original.gates.count)
            XCTAssertEqual(run.current.gates.canShowSubject, original.gates.canShowSubject)
            XCTAssertEqual(run.current.subjectX, original.subjectX)
            XCTAssertEqual(run.current.versionMatches, original.versionMatches)
            XCTAssertEqual(run.current.projection?.beat, original.projection?.beat)
            XCTAssertEqual(run.current.position, original.position)
        }
    }
}
#endif
