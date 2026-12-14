#if DEBUG
import XCTest
import simd
@testable import ViewFinder

final class SpatialTrialTests: XCTestCase {
    private let world = UUID()
    private var route: SpatialRoute { SpatialRoute(world: world, origin: .zero, end: [4, 0, 0])! }

    func testP1StraightAndDiagonalContactNeedsPositiveSide() throws {
        for end in [SIMD3<Double>(4, 0, 0), SIMD3<Double>(sqrt(8), 0, -sqrt(8))] {
            let route = try XCTUnwrap(SpatialRoute(world: world, origin: .zero, end: end))
            var replay = GateReplay(route: route)
            var changes: [Int] = []
            for i in 0...20 {
                let before = replay.count
                replay.observe(route.forward * (Double(i) / 5), time: Double(i) / 10, world: world)
                if replay.count != before { changes.append(i) }
            }
            XCTAssertEqual(changes, [6, 11, 16])
            XCTAssertEqual(route.local(route.center(of: 3)).x, 3, accuracy: 1e-12)
        }
        XCTAssertNil(SpatialRoute(world: world, origin: .zero, end: [0, 4, 0]))
    }

    func testP2IntersectionRatherThanEndpoint() {
        for (a, b, h, expected) in [(0.5, 0.2, 0.0, 0), (0.1, 0.4, 0.0, 1), (0.1, 0.1, 0.6, 0)] {
            var replay = GateReplay(route: route)
            replay.observe([0.9, h, a], time: 0, world: world)
            replay.observe([1.1, h, b], time: 0.1, world: world)
            XCTAssertEqual(replay.count, expected)
        }
    }

    func testP3ReverseStopAndWrongGate() {
        for x in [[1.1, 0.9], [0.9, 1, 0.9], [0.9, 0.9], [1.9, 2.1], [1, 1.1]] {
            var replay = GateReplay(route: route)
            for (index, s) in x.enumerated() {
                replay.observe([s, 0, 0], time: Double(index) / 10, world: world)
            }
            XCTAssertEqual(replay.count, 0)
        }
    }

    func testP4NoRecountOrGapBridging() {
        var replay = GateReplay(route: route)
        for (index, x) in [0.9, 1.1, 0.9, 1.1].enumerated() {
            replay.observe([x, 0, 0], time: Double(index) / 10, world: world)
        }
        XCTAssertEqual(replay.count, 1)
        for failure in 0..<5 {
            var interrupted = GateReplay(route: route)
            interrupted.observe([0.9, 0, 0], time: 0, world: world)
            interrupted.observe(failure == 0 ? nil : [failure == 4 ? 3.1 : 1.1, 0, 0],
                                time: failure == 3 ? 1 : 0.1, world: failure == 1 ? UUID() : world,
                                discontinuity: failure == 2)
            interrupted.observe([1.2, 0, 0], time: 0.2, world: world)
            XCTAssertEqual(interrupted.count, 0)
        }
    }

    func testP5SubjectAndPositionFailSeparately() {
        var replay = GateReplay(route: route)
        replay.observe([0.9, 0, 0], time: 0, world: world)
        replay.observe([1.1, 0, 0], time: 0.1, world: world, subjectVisible: false)
        XCTAssertEqual(replay.count, 1)
        XCTAssertFalse(replay.canShowSubject)
        replay.observe(nil, time: 0.2, world: world)
        XCTAssertTrue(replay.canShowSubject)
        XCTAssertFalse(replay.hasPose)
        XCTAssertEqual(replay.count, 1)
    }

    func testScaleTrialRejectsStaleOrInterruptedSamplesAndMeasuresHorizontalDistance() throws {
        var trials = ScaleTrials()
        trials.observe(point: .zero, time: 0, horizontalPlane: false)
        trials.mark(at: 0)
        XCTAssertFalse(trials.measuring)
        trials.observe(point: .zero, time: 1, horizontalPlane: true)
        trials.mark(at: 1)
        trials.observe(point: [1, 0, 0], time: 1.1, horizontalPlane: true)
        XCTAssertEqual(trials.invalid, 1)
        trials.mark(at: 1.4)
        XCTAssertFalse(trials.measuring)
        for i in 0...10 {
            let t = 2 + Double(i) / 10
            trials.observe(point: [0, Double(i) / 20, Double(i) * 0.41], time: t, horizontalPlane: true)
            if i == 0 || i == 10 { trials.mark(at: t) }
        }
        XCTAssertEqual(try XCTUnwrap(trials.errors.first), 0.1, accuracy: 1e-8)
    }

    func testRestartRequiresReviewedWorldAndNewSegment() {
        var replay = GateReplay(route: route)
        replay.observe([0.9, 0, 0], time: 0, world: world)
        replay.observe(nil, time: 0.1, world: world)
        replay.confirmAlignment(world: UUID())
        replay.observe([0.9, 0, 0], time: 0.2, world: world)
        replay.observe([1.1, 0, 0], time: 0.3, world: world)
        XCTAssertTrue(replay.needsReview)
        XCTAssertEqual(replay.count, 0)
        replay.confirmAlignment(world: world)
        replay.observe([1.1, 0, 0], time: 0.4, world: world)
        XCTAssertEqual(replay.count, 0)
        replay.observe([0.9, 0, 0], time: 0.5, world: world)
        replay.observe([1.1, 0, 0], time: 0.6, world: world)
        XCTAssertEqual(replay.count, 1)
    }

    func testSyntheticProjectionSeparatesGateAndBeatAndWithdrawsOnFailure() throws {
        let route = try XCTUnwrap(SpatialRoute(world: world, origin: .zero, end: [0, 0, 4]))
        var replay = GateReplay(route: route)
        replay.observe(.zero, time: 0, world: world)
        var projection = matrix_identity_double4x4
        projection.columns.2.w = 1
        func layout(_ seconds: Double) -> ReplayProjection? {
            ReplayProjection(replay: replay, clipFromWorld: projection, elapsed: seconds, duration: 8)
        }
        let start = try XCTUnwrap(layout(0))
        let late = try XCTUnwrap(layout(12))
        XCTAssertEqual(start.gates.map(\.number), [3, 2, 1])
        XCTAssertEqual(late.gates.last?.number, 1)
        XCTAssertTrue(late.gates.last?.isCurrent == true)
        XCTAssertEqual(start.chevron.count, 3)
        XCTAssertNotEqual(start.beat, late.beat)
        XCTAssertEqual(late.beat, layout(8)?.beat)
        projection.columns.3.x = 3
        XCTAssertEqual(layout(8)?.edge, [1, 0.5])
        replay.observe(nil, time: 0.1, world: world)
        XCTAssertNil(layout(8))
    }

    func testTrialClockRejectsCrossEpochGapsAndReversalWithoutRebasing() throws {
        var clock = TrialClock()
        XCTAssertFalse(try clock.acceptVideo(40))
        XCTAssertFalse(try clock.acceptAudio(40.01, duration: 0.01))
        XCTAssertTrue(try clock.acceptVideo(40.03))
        XCTAssertFalse(try clock.acceptAudio(40.02, duration: 0.02))
        XCTAssertTrue(try clock.acceptAudio(40.04, duration: 0.02))
        XCTAssertEqual(clock.firstVideo, 40.03)
        XCTAssertEqual(clock.firstAudio, 40.04)
        XCTAssertThrowsError(try clock.acceptVideo(40.03))
        XCTAssertThrowsError(try clock.acceptAudio(.nan, duration: 0.02))
        XCTAssertThrowsError(try clock.acceptAudio(40.06, duration: .nan))
        XCTAssertThrowsError(try clock.acceptVideo(42))
        var mismatch = TrialClock()
        XCTAssertFalse(try mismatch.acceptAudio(4, duration: 0.02))
        XCTAssertThrowsError(try mismatch.acceptVideo(100_000))
    }

    private func sequence(missingAudio: Range<Int> = 0..<0, missingVideo: Range<Int> = 0..<0) throws -> TrialClock {
        var clock = TrialClock()
        _ = try clock.acceptAudio(9.98, duration: 0.02)
        for index in 0..<50 {
            let pts = 10 + Double(index) / 50
            if !missingVideo.contains(index) { _ = try clock.acceptVideo(pts) }
            if !missingAudio.contains(index) { _ = try clock.acceptAudio(pts, duration: 0.02) }
        }
        return clock
    }

    func testHalfSecondMissingAudioTailAndEncodedDurationMismatch() throws {
        let valid = try sequence()
        XCTAssertTrue(valid.complete(fps: 50))
        XCTAssertEqual(valid.audioDuration, 1, accuracy: 1e-9)
        XCTAssertTrue(valid.matchesTracks(fps: 50, picture: (0, 1), sound: (0, 1)))
        XCTAssertFalse(valid.matchesTracks(fps: 50, picture: (0, 1), sound: (0, 0.5)))
        XCTAssertFalse(valid.matchesTracks(fps: 50, picture: (0, 1), sound: (0.12, 1)))
        XCTAssertFalse(valid.matchesTracks(fps: 50, picture: (0, 0.4), sound: (0, 0.4)))
        let short = try sequence(missingAudio: 25..<50)
        XCTAssertEqual(try XCTUnwrap(short.audioEnd), 10.5, accuracy: 1e-9)
        XCTAssertFalse(short.complete(fps: 50))
    }

    func testInteriorGapsInvalidateEvenWhenBothLastSamplesArrive() throws {
        let audioGap = try sequence(missingAudio: 15..<21)
        let videoGap = try sequence(missingVideo: 25..<31)
        XCTAssertEqual(audioGap.largestAudioGap, 0.12, accuracy: 1e-9)
        XCTAssertEqual(videoGap.largestFrameGap, 0.14, accuracy: 1e-9)
        for clock in [audioGap, videoGap] {
            XCTAssertEqual(try XCTUnwrap(clock.audioEnd), 11, accuracy: 1e-9)
            XCTAssertEqual(try XCTUnwrap(clock.video), 10.98, accuracy: 1e-9)
            XCTAssertFalse(clock.complete(fps: 50))
        }
    }

    #if canImport(UIKit)
    func testSpatialWriterRotationIsCheckedOnReadback() throws {
        XCTAssertEqual(try SpatialMovie.expectedRotation(.landscapeRight), 0)
        XCTAssertEqual(try SpatialMovie.expectedRotation(.landscapeLeft), 180)
        XCTAssertEqual(try SpatialMovie.expectedRotation(.portraitUpsideDown), -90)
        let portrait = try SpatialMovie.expectedRotation(.portrait)
        XCTAssertTrue(OriginalInspection.matchesRotation(.init(rotationAngle: .pi / 2), expectedDegrees: portrait))
        XCTAssertFalse(OriginalInspection.matchesRotation(.identity, expectedDegrees: portrait))
        XCTAssertThrowsError(try SpatialMovie.expectedRotation(.unknown))
    }
    #endif

    func testLosingGroundDuringMeasurementInvalidatesStart() {
        var trials = ScaleTrials()
        trials.observe(point: .zero, time: 1, horizontalPlane: true)
        trials.mark(at: 1)
        trials.observe(point: .zero, time: 1.1, horizontalPlane: false)
        trials.observe(point: .zero, time: 1.2, horizontalPlane: true)
        trials.mark(at: 1.2)
        XCTAssertEqual(trials.invalid, 1)
        XCTAssertTrue(trials.measuring)
        XCTAssertTrue(trials.errors.isEmpty)
    }
}
#endif
