import XCTest
@testable import ViewFinder

final class FramingTests: XCTestCase {
    func testOrientationAndMirrorRoundTrip() throws {
        for size in [CGSize(width: 720, height: 1280), CGSize(width: 1920, height: 1080)] {
            for mirror in [false, true] {
                let mapping = try XCTUnwrap(PreviewMapping(source: size, viewport: .init(width: 300, height: 400), mirrored: mirror))
                let original = CGPoint(x: 0.333, y: 0.4)
                let visible = mapping.display(original)
                XCTAssertEqual(visible.x > 150, mirror)
                let back = try XCTUnwrap(mapping.source(visible))
                XCTAssertEqual(original.x, back.x, accuracy: 1e-8)
                XCTAssertEqual(original.y, back.y, accuracy: 1e-8)
                XCTAssertNil(mapping.source(.init(x: -5000, y: 0)))
            }
        }
        XCTAssertNil(PreviewMapping(source: .zero, viewport: .zero, mirrored: false))
    }

    func testCropsStayWithinObservedFrameAndPreserveSubject() {
        let subject = CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2)
        let options = FramingOption.options(for: subject)
        XCTAssertEqual(options.count, 3)
        for option in options {
            XCTAssertTrue(option.crop.contains(subject))
            XCTAssertEqual((subject.midX - option.crop.minX) / option.crop.width, option.target.x, accuracy: 1e-8)
        }
        XCTAssertTrue(FramingOption.options(for: CGRect(x: 0, y: 0, width: 0.02, height: 0.1)).isEmpty)
    }

    func testAlignmentNeedsFreshSamplesAndHysteresis() {
        var gate = AlignmentGate()
        let feedback = stride(from: 0, through: 600, by: 100).filter {
            gate.update(ms: $0, degrees: $0 == 600 ? 3 : 2, dx: $0 == 600 ? 0.08 : 0.05, dy: 0)
        }
        XCTAssertEqual(feedback, [400])
        XCTAssertTrue(gate.aligned)
        XCTAssertFalse(gate.update(ms: 700, degrees: 3.01, dx: 0, dy: 0))
        XCTAssertFalse(gate.aligned)
    }

    func testInvalidAlignmentNeverAccumulatesOldTime() {
        var gate = AlignmentGate()
        let hits = [0,100,200,300,400,500,600,700,800].filter {
            gate.update(ms: $0, degrees: 2, dx: $0 == 300 ? 0.051 : 0, dy: 0)
        }
        XCTAssertEqual(hits, [800])
        XCTAssertFalse(gate.update(ms: 900, degrees: nil, dx: 0, dy: 0))
        XCTAssertFalse(gate.aligned)
        for ms in [1000,1100,1200,1200,1500,1600,1700] {
            XCTAssertFalse(gate.update(ms: ms, degrees: 0, dx: 0, dy: 0))
        }
    }

    func testTimingPulseCanPrecedeAlignmentAndDoesNotRepeat() {
        var timing = TimingGate()
        XCTAssertTrue(timing.observe(ms: 1000, offset: .zero))
        XCTAssertFalse(timing.observe(ms: 1100, offset: .zero))
        XCTAssertFalse(timing.observe(ms: 1200, offset: CGPoint(x: 0.2, y: 0)))
        XCTAssertTrue(timing.observe(ms: 1500, offset: .zero))
        XCTAssertFalse(timing.observe(ms: 1600, offset: nil))
    }
}
