import AVFoundation
import XCTest
@testable import ViewFinder

final class FrameAnalyzerTests: XCTestCase {
    func testConfidenceOrLargeJumpInvalidatesUntilNewTap() throws {
        for variant in 0...3 {
            var tracker = TrackContinuity(seed: CGPoint(x: 0.4, y: 0.5))
            let box = try XCTUnwrap(tracker.rect)
            XCTAssertTrue(tracker.advance(to: box, confidence: 0.99, time: 0))
            let next = variant == 0 ? box.offsetBy(dx: 0.3, dy: 0) : box
            let time = variant == 1 ? 0.21 : variant == 2 ? 0 : 0.09
            XCTAssertFalse(tracker.advance(to: next, confidence: variant == 3 ? 0.4 : 1, time: time))
            XCTAssertNil(tracker.rect)
            XCTAssertFalse(tracker.advance(to: box, confidence: 1, time: 0.25))
        }
    }

    func testFirstResultMayNotAdoptNewSubjectAfterStaleTap() throws {
        var tracker = TrackContinuity(seed: .init(x: 0.6, y: 0.5), sampledAt: 10)
        let box = try XCTUnwrap(tracker.rect)
        XCTAssertFalse(tracker.advance(to: box, confidence: 1, time: 10.25))
        XCTAssertNil(tracker.rect)
    }

    func testVisionCoordinatesAndEdgeSelection() throws {
        let rect = try XCTUnwrap(TrackContinuity(seed: .init(x: 0.01, y: 1)).rect)
        XCTAssertEqual(rect.maxY, 1, accuracy: 1e-8)
        XCTAssertEqual(FrameAnalyzer.flip(rect).minY, 0, accuracy: 1e-8)
        XCTAssertEqual(FrameAnalyzer.flip(FrameAnalyzer.flip(rect)).minY, rect.minY, accuracy: 1e-8)
        XCTAssertNil(TrackContinuity(seed: CGPoint(x: 3, y: 4)).rect)
    }

    func testMeterMeasuresCodeLevelsNotSensorSaturation() {
        var meter = SignalMeter()
        XCTAssertTrue(meter.record(blue: 255, green: 255, red: 255))
        XCTAssertFalse(meter.record(blue: 0, green: 0, red: 0))
        XCTAssertFalse(meter.record(blue: 0, green: 0, red: 0))
        XCTAssertEqual(meter.metrics.histogram.count, 48)
        XCTAssertEqual(meter.metrics.histogram.first, 1)
        XCTAssertEqual(meter.metrics.histogram.last, 0.5)
        XCTAssertEqual(meter.metrics.average, 1.0 / 3, accuracy: 0.001)
        XCTAssertEqual(meter.metrics.nearWhite, 1.0 / 3, accuracy: 0.001)
        XCTAssertEqual(meter.metrics.nearBlack, 2.0 / 3, accuracy: 0.001)
    }

    func testFreshnessRejectsDelayedFutureAndInvalidTimes() {
        let frame = FrameSample(time: 2, size: .init(width: 32, height: 48), rect: nil, lost: false,
                                light: SignalMeter().metrics, zebra: [], thumbnail: nil)
        XCTAssertTrue(frame.fresh(at: 2.19))
        XCTAssertFalse(frame.fresh(at: 2.201))
        XCTAssertFalse(frame.fresh(at: 1.999))
        XCTAssertFalse(frame.fresh(at: .nan))
    }

    func testExtendedVideoNeverSuggestsExposureBiasFromDarkPreviewAlone() {
        var camera = CameraState()
        camera.evRange = -2...2
        camera.mode = .video
        camera.shutter = 1.0 / 60
        let dark = FrameSample(time: 0, size: CGSize(width: 16, height: 9), rect: nil, lost: false,
                               light: SignalMeter().metrics, zebra: [], thumbnail: nil)
        for color in [MovieColor.log, .log2, .hdr] {
            camera.movieProfile = MovieProfile(width: 1920, height: 1080, fps: 30, color: color)
            XCTAssertNil(camera.advice(for: dark)?.adjustment)
        }
        camera.mode = .photo
        XCTAssertEqual(camera.advice(for: dark)?.adjustment, .ev(0.3))
    }
}
