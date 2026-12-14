import CoreVideo
import XCTest
@testable import ViewFinder

final class SubjectFeatureTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 384, height: 288)
    private enum Pattern { case target, impostor, background, blank }
    private struct NoMask: SubjectMaskProvider {
        func mask(_ image: SubjectImage, seed: CGPoint, include: [CGPoint],
                  exclude: [CGPoint]) async -> SubjectSegmentation? { nil }
    }

    private func box(_ left: Int) -> CGRect {
        CGRect(x: CGFloat(left) / canvas.width, y: 108 / canvas.height,
               width: 72 / canvas.width, height: 72 / canvas.height)
    }

    /// Deterministic 12 x 12 marker. Paint only the visible portion, leaving
    /// the rest of the original landmark genuinely absent from the buffer.
    private func frame(_ time: Double, left: [Int], pattern: Pattern = .target,
                       inset: CGFloat = 0) throws -> SubjectImage {
        var output: CVPixelBuffer?
        let w = Int(canvas.width), h = Int(canvas.height)
        XCTAssertEqual(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &output), kCVReturnSuccess)
        let input = try XCTUnwrap(output)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(input, []), kCVReturnSuccess)
        let pitch = CVPixelBufferGetBytesPerRow(input)
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(input))
        for y in 0..<h {
            let row = bytes.advanced(by: pitch * y).assumingMemoryBound(to: UInt32.self)
            row.initialize(repeating: 0xff808080, count: w)
            guard pattern != .blank else { continue }
            if pattern == .background {
                for x in 0..<w where abs(x - w / 2) > 60 || abs(y - h / 2) > 60 {
                    row[x] = (x / 11 + y / 13).isMultiple(of: 2) ? 0xff101010 : 0xffeeeeee
                }
            }
            guard (108..<180).contains(y) else { continue }
            for origin in left {
                for x in max(0, origin)..<min(w, origin + 72) {
                    let i = (x - origin) / 6, j = (y - 108) / 6
                    let white = (i * 7 + j * 13 + 3 * i * j + i * i) % 23 < 11
                    var pixel: UInt32 = white ? 0xffc0c0c0 : 0xff3f3f3f
                    if pattern == .impostor, i == 6, j == 5 {
                        // Same luma and position, different color in one cell.
                        pixel = white ? 0xffff81ff : 0xff7e007e
                    }
                    row[x] = pixel
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(input, [])
        return try XCTUnwrap(SubjectImage(input, time: time, aperture: canvas.insetBy(dx: inset, dy: 0)))
    }

    func testTapFallsBackToLocalTextureWithoutInventingMaskOrClaimingBlankSky() throws {
        let seed = CGPoint(x: 0.5, y: 0.5)
        let tracker = SubjectTracker(.tap(seed), image: try frame(1, left: [156]), segmenter: NoMask())
        let found = tracker.update(try frame(1.10, left: [156]))
        XCTAssertTrue(found.usesLocalFeatures)
        XCTAssertNil(found.method)
        XCTAssertTrue(found.contour.isEmpty)
        XCTAssertEqual(try XCTUnwrap(found.anchor).x, seed.x, accuracy: 0.001)
        let blank = try frame(1, left: [], pattern: .blank)
        XCTAssertNil(SubjectFeatures.local(blank, at: seed))
        let sky = try frame(1, left: [], pattern: .background)
        XCTAssertNil(SubjectFeatures.local(sky, at: seed))
        let manual = SubjectTracker(.region(CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)), image: sky)
        let failed = manual.update(try frame(1.05, left: [], pattern: .background))
        XCTAssertTrue(failed.lost)
        XCTAssertNotNil(failed.failureReason)
        XCTAssertNil(failed.box)
    }

    func testManualBoxClipsContinuouslyAndDoesNotMoveAnchorToVisibleCenter() throws {
        let tracker = SubjectTracker(.region(box(24)), image: try frame(1, left: [24]), allowRecovery: true)
        for (index, left) in [24, 15, 6, -3, -12, -21, -30].enumerated() {
            let found = tracker.update(try frame(1.05 + Double(index) * 0.05, left: [left]))
            let visible = try XCTUnwrap(found.box)
            XCTAssertEqual(found.partial, left < 0)
            XCTAssertEqual(visible.width * canvas.width, CGFloat(72 + min(left, 0)), accuracy: 2.8)
            XCTAssertEqual(try XCTUnwrap(found.anchor).x * canvas.width, CGFloat(left + 36), accuracy: 2.8)
            XCTAssertGreaterThanOrEqual(visible.minX, 0)
        }
        let beyond = tracker.update(try frame(1.40, left: [-39]))
        XCTAssertNil(beyond.anchor)
        XCTAssertNil(beyond.box)
        XCTAssertTrue(beyond.recovering)
        for t in [1.50, 1.60, 1.70] {
            let hidden = tracker.update(try frame(t, left: []))
            XCTAssertNil(hidden.anchor)
            XCTAssertNil(hidden.box)
            XCTAssertTrue(hidden.recovering)
        }
        let first = tracker.update(try frame(1.75, left: [-21]))
        XCTAssertTrue(first.recovering)
        XCTAssertNil(first.anchor)
        XCTAssertNil(first.box)
        let second = tracker.update(try frame(1.80, left: [-21]))
        XCTAssertTrue(second.partial)
        XCTAssertEqual(try XCTUnwrap(second.anchor).x * canvas.width, 15, accuracy: 2.8)
    }

    func testRecoveryCannotUseSimilarColorSwapOrTwoEquallyGoodTargets() throws {
        let reference = try frame(1, left: [156])
        let tracker = SubjectTracker(.region(box(156)), image: reference, allowRecovery: true)
        XCTAssertNotNil(try tracker.update(frame(1.05, left: [156])).anchor)
        XCTAssertTrue(try tracker.update(frame(1.10, left: [])).recovering)
        for time in [1.15, 1.20] {
            let wrong = tracker.update(try frame(time, left: [156], pattern: .impostor))
            XCTAssertTrue(wrong.recovering)
            XCTAssertNil(wrong.box)
        }
        let same = try frame(1.25, left: [120, 192])
        let duplicates = tracker.update(same)
        XCTAssertNil(duplicates.anchor)
        XCTAssertEqual(duplicates.failureReason, "存在多个相似目标")
        XCTAssertNil(try tracker.update(frame(1.30, left: [156])).anchor)
        XCTAssertNil(try tracker.update(frame(1.35, left: [])).anchor)
        XCTAssertNil(try tracker.update(frame(1.40, left: [156])).anchor)
        XCTAssertNotNil(try tracker.update(frame(1.45, left: [156])).anchor)
    }

    func testCrossingCannotLoosenTheMotionGateByCausingARecovery() throws {
        let tracker = SubjectTracker(.region(box(156)), image: try frame(1, left: [156]), allowRecovery: true)
        XCTAssertNotNil(try tracker.update(frame(1.05, left: [156])).anchor)
        for time in [1.10, 1.15, 1.20, 1.25] {
            let crossing = tracker.update(try frame(time, left: [192]))
            XCTAssertTrue(crossing.recovering)
            XCTAssertNil(crossing.anchor)
            XCTAssertNil(crossing.box)
        }
    }

    func testRecoveryRequiresOptInFreshFramesAndAnUnexpiredOriginalIdentity() throws {
        let original = try frame(1, left: [156])
        let visible = try frame(1.05, left: [156])
        let gone = try frame(1.10, left: [])
        let disabled = SubjectTracker(.region(box(156)), image: original)
        XCTAssertNotNil(disabled.update(visible).box)
        XCTAssertTrue(disabled.update(gone).lost)
        XCTAssertNil(try disabled.update(frame(1.15, left: [156])).box)
        for invalid in [gone, try frame(1.31, left: [156]), try frame(1.15, left: [156], inset: 2)] {
            let tracker = SubjectTracker(.region(box(156)), image: original, allowRecovery: true)
            XCTAssertNotNil(tracker.update(visible).box)
            XCTAssertTrue(tracker.update(gone).recovering)
            XCTAssertTrue(tracker.update(invalid).lost)
            XCTAssertNil(try tracker.update(frame(1.16, left: [156])).box)
        }
        let timeout = SubjectTracker(.region(box(156)), image: original, allowRecovery: true)
        XCTAssertNotNil(timeout.update(visible).box)
        for t in [1.10, 1.25, 1.40, 1.55, 1.70, 1.81] {
            XCTAssertTrue(try timeout.update(frame(t, left: [])).recovering)
        }
        let expired = timeout.update(try frame(1.86, left: [156]))
        XCTAssertTrue(expired.lost)
        XCTAssertEqual(expired.failureReason, "主体重识别超时")
        XCTAssertNil(expired.box)
    }
}
