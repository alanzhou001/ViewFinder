import CoreVideo
import XCTest
@testable import ViewFinder

final class SubjectIdentityTests: XCTestCase {
    private let a = CGRect(x: 0.42, y: 0.43, width: 0.14, height: 0.14)
    private let b = CGRect(x: 0.48, y: 0.43, width: 0.14, height: 0.14)
    private let aperture = CGRect(x: 4, y: 2, width: 992, height: 796)
    private enum Pattern { case vertical, horizontal, covered, facade }

    /// A and B use the same two BGRA colors in equal proportions. The occluder
    /// has their mean color. Only the arrangement of the two tones distinguishes A and B.
    private func buffer(_ pattern: Pattern, in box: CGRect) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        let attributes = [kCVPixelBufferBytesPerRowAlignmentKey: 256] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(nil, 1000, 800, kCVPixelFormatType_32BGRA, attributes, &output),
                       kCVReturnSuccess)
        let input = try XCTUnwrap(output)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(input, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(input, []) }
        let pitch = CVPixelBufferGetBytesPerRow(input)
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(input))
        let left = Int((1000 * box.minX).rounded()), top = Int((800 * box.minY).rounded())
        let width = Int((1000 * box.width).rounded()), height = Int((800 * box.height).rounded())
        for y in 0..<800 {
            let row = bytes.advanced(by: pitch * y).assumingMemoryBound(to: UInt32.self)
            row.initialize(repeating: 0xff887050, count: 1000)
            guard pattern != .covered, (top..<(top + height)).contains(y) else { continue }
            for x in left..<(left + width) {
                if pattern == .facade {
                    let i = (x - left) * 8 / width, j = (y - top) * 8 / height
                    let on = (i * 7 + 3 * j + i * j * 2) % 11 < 5
                    row[x] = on ? 0xff202529 : 0xffd4e2f4
                    continue
                }
                let dark = pattern == .vertical ? x < left + width / 2 : y < top + height / 2
                row[x] = dark ? 0xff603020 : 0xffb0b080
            }
        }
        return input
    }

    private func patch(_ pattern: Pattern, in box: CGRect) throws -> SubjectPatch {
        let source = try buffer(pattern, in: box)
        let image = try XCTUnwrap(SubjectImage(source, time: 1, aperture: aperture))
        return try XCTUnwrap(image.patch(in: box))
    }

    func testDownscaledCopyPreservesFullFrameGeometryAndSurvivesBufferReuse() throws {
        let box = CGRect(x: 0.12, y: 0.08, width: 0.24, height: 0.16)
        let input = try buffer(.vertical, in: box)
        XCTAssertGreaterThan(CVPixelBufferGetBytesPerRow(input), 4000)
        let image = try XCTUnwrap(SubjectImage(input, time: 1.125, aperture: aperture))
        XCTAssertEqual(image.time, 1.125)
        XCTAssertEqual(image.size, CGSize(width: 1000, height: 800))
        XCTAssertEqual(image.aperture, aperture)
        XCTAssertEqual(CVPixelBufferGetWidth(image.pixels), 640)
        XCTAssertEqual(CVPixelBufferGetHeight(image.pixels), 512)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(image.pixels), kCVPixelFormatType_32BGRA)
        // Simulate capture reusing its source storage while the async job still holds the copy.
        XCTAssertEqual(CVPixelBufferLockBaseAddress(input, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(input, []) }
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(input))
        memset(bytes, 0, CVPixelBufferGetBytesPerRow(input) * 800)
        let expected = SubjectPatch(cells: (0..<64).map { $0 % 8 < 4 ? 52 : 170 })
        let saved = try XCTUnwrap(image.patch(in: box))
        XCTAssertTrue(expected.matches(saved, recovery: true))
        let flipped = try XCTUnwrap(image.patch(in: CGRect(x: 0.12, y: 0.76, width: 0.24, height: 0.16)))
        XCTAssertFalse(expected.matches(flipped, recovery: false))
        XCTAssertNil(image.patch(in: CGRect(x: 0, y: 0, width: 7.0 / 640, height: 1)))
        XCTAssertNil(image.patch(in: box.offsetBy(dx: -0.2, dy: 0)))
    }

    #if DEBUG
    /// The segmenter is scripted, but Vision actually tracks the BGRA frames.
    private struct FixtureMasks: SubjectMaskProvider {
        let rect: CGRect
        func mask(_ image: SubjectImage, seed: CGPoint, include: [CGPoint],
                     exclude: [CGPoint]) async -> SubjectSegmentation? {
            guard rect.contains(seed), include.allSatisfy(rect.contains), exclude.allSatisfy({ !rect.contains($0) }) else {
                return nil
            }
            return SubjectSegmentation(method: .iterative, box: rect, contour: [rect.origin,
                .init(x: rect.maxX, y: rect.minY), .init(x: rect.midX, y: rect.maxY)])
        }
    }

    private func awaitMask(_ tracker: SubjectTracker) async throws {
        for _ in 0..<100 {
            if tracker.maskReady { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("No result from fixture segmenter")
    }

    func testTapThroughTrackingRejectsStaleMaskAndNeedsOptInToRecover() async throws {
        let seed = CGPoint(x: 0.47, y: 0.50)
        let selection = SubjectSelection.refine(seed: seed, include: [.init(x: 0.50, y: 0.51)],
                                                exclude: [.init(x: 0.8, y: 0.1)])
        let target = try buffer(.vertical, in: a), screen = try buffer(.covered, in: a)
        func sample(_ input: CVPixelBuffer, _ time: Double) throws -> SubjectImage {
            try XCTUnwrap(SubjectImage(input, time: time, aperture: aperture))
        }
        let reference = try sample(target, 1)
        let provider = FixtureMasks(rect: a)
        let stale = SubjectTracker(selection, image: reference, segmenter: provider)
        try await awaitMask(stale)
        XCTAssertTrue(try stale.update(sample(target, 1.201)).lost)
        for recover in [false, true] {
            let tracker = SubjectTracker(selection, image: reference, allowRecovery: recover, segmenter: provider)
            try await awaitMask(tracker)
            let seen = tracker.update(try sample(target, 1.05))
            XCTAssertEqual(try XCTUnwrap(seen.anchor).x, seed.x, accuracy: 1e-6)
            XCTAssertEqual(seen.contour.count, 3)
            let gone = tracker.update(try sample(screen, 1.10))
            XCTAssertNil(gone.box)
            XCTAssertEqual(gone.lost, !recover)
            XCTAssertEqual(gone.recovering, recover)
            if recover {
                try await awaitMask(tracker)
                // A confident mask from the occluded image is insufficient.
                XCTAssertNil(try tracker.update(sample(target, 1.15)).box)
                try await awaitMask(tracker)
                let back = tracker.update(try sample(target, 1.20))
                XCTAssertNotNil(back.box)
                XCTAssertEqual(try XCTUnwrap(back.anchor).x, seed.x, accuracy: 1e-6)
            }
        }
    }
    #endif

    func testManualRegionUsesTwoRealVisionObservationsAndDropsAnOccluder() throws {
        let original = try buffer(.vertical, in: a)
        let image = try XCTUnwrap(SubjectImage(original, time: 1, aperture: aperture))
        let next = try XCTUnwrap(SubjectImage(original, time: 1.05, aperture: aperture))
        let hidden = try XCTUnwrap(SubjectImage(try buffer(.covered, in: a), time: 1.10, aperture: aperture))
        let tracker = SubjectTracker(.region(a), image: image)
        let observation = tracker.update(next)
        let box = try XCTUnwrap(observation.box)
        XCTAssertTrue(SubjectIdentity.overlaps(a, box, minimum: 0.85))
        XCTAssertTrue(tracker.update(hidden).lost)
        XCTAssertNil(tracker.update(next).box)
    }

    func testManualRegionTracksASmallTranslationOfADistinctiveFacade() throws {
        let moved = a.offsetBy(dx: 0.016, dy: -0.01)
        let image = try XCTUnwrap(SubjectImage(try buffer(.facade, in: a), time: 1, aperture: aperture))
        let next = try XCTUnwrap(SubjectImage(try buffer(.facade, in: moved), time: 1.05, aperture: aperture))
        let tracker = SubjectTracker(.region(a), image: image)
        let box = try XCTUnwrap(tracker.update(next).box)
        XCTAssertEqual(box.midX, moved.midX, accuracy: 0.009)
        XCTAssertEqual(box.midY, moved.midY, accuracy: 0.009)
    }

    func testS2HighConfidenceCrossingRejectsDisplacementWithoutRelyingOnTexture() throws {
        let original = try patch(.vertical, in: a)
        let other = try patch(.vertical, in: b)
        XCTAssertTrue(original.matches(other, recovery: true))
        XCTAssertTrue(SubjectIdentity.overlaps(a, b, minimum: 0.3999))
        XCTAssertFalse(SubjectIdentity.overlaps(a, b, minimum: 0.4001))
        var subject = SubjectIdentity(original: original, box: a, time: 1)
        XCTAssertFalse(subject.accept(b, patch: other, confidence: 0.99, at: 1.05, redetected: false))
        XCTAssertTrue(subject.hidden)
        XCTAssertEqual(subject.box, a)
        XCTAssertEqual(subject.time, 1)
    }

    func testS2SamePositionRejectsOtherTextureAndOccludedDetail() throws {
        let original = try patch(.vertical, in: a)
        for next in [Pattern.horizontal, .covered] {
            let other = try patch(next, in: a)
            XCTAssertFalse(original.matches(other, recovery: false))
            var subject = SubjectIdentity(original: original, box: a, time: 1)
            XCTAssertFalse(subject.accept(a, patch: other, confidence: 0.99, at: 1.05, redetected: false))
            XCTAssertTrue(subject.hidden)
        }
    }

    func testS3OcclusionRequiresIndependentRecoveryOfOriginalTexture() throws {
        let original = try patch(.vertical, in: a)
        let nearby = a.offsetBy(dx: 0.01, dy: 0)
        let occluder = try patch(.covered, in: a)
        let intruder = try patch(.horizontal, in: nearby)
        let restored = try patch(.vertical, in: nearby)
        var subject = SubjectIdentity(original: original, box: a, time: 1)
        XCTAssertFalse(subject.accept(a, patch: occluder, confidence: 0.99, at: 1.05, redetected: false))
        XCTAssertTrue(subject.hidden)
        XCTAssertTrue(SubjectIdentity.overlaps(a, nearby, minimum: 0.7))
        XCTAssertFalse(subject.accept(nearby, patch: intruder, confidence: 0.99, at: 1.1, redetected: true))
        XCTAssertEqual(subject.time, 1)
        XCTAssertEqual(subject.box, a)
        var unconfirmed = subject
        XCTAssertFalse(unconfirmed.accept(nearby, patch: restored, confidence: 1, at: 1.15, redetected: false))
        var weak = subject
        XCTAssertFalse(weak.accept(nearby, patch: restored, confidence: 0.69, at: 1.15, redetected: true))
        let shifted = a.offsetBy(dx: 0.03, dy: 0)
        var displaced = subject
        let shiftedPatch = try patch(.vertical, in: shifted)
        XCTAssertTrue(original.matches(shiftedPatch, recovery: true))
        XCTAssertFalse(displaced.accept(shifted, patch: shiftedPatch, confidence: 1, at: 1.15, redetected: true))
        XCTAssertTrue(subject.accept(nearby, patch: restored, confidence: 0.99, at: 1.15, redetected: true))
        XCTAssertFalse(subject.hidden)
        XCTAssertEqual(subject.box, nearby)
        XCTAssertEqual(subject.time, 1.15)
    }

    func testS4LateReplayedAndInvalidEvidenceCannotAdvanceLastConfirmedTime() throws {
        let original = try patch(.vertical, in: a)
        XCTAssertTrue(SubjectIdentity.current(1, at: 1.2))
        XCTAssertFalse(SubjectIdentity.current(1, at: 1.201))
        XCTAssertFalse(SubjectIdentity.current(1, at: 0.999))
        XCTAssertFalse(SubjectIdentity.current(.nan, at: 1.1))
        for stamp in [0.999, 1, 1.201, .infinity, .nan] {
            var subject = SubjectIdentity(original: original, box: a, time: 1)
            subject.hide()
            XCTAssertFalse(subject.accept(a, patch: original, confidence: 1, at: stamp, redetected: true))
            XCTAssertTrue(subject.hidden)
            XCTAssertEqual(subject.time, 1)
        }
    }

    func testS4FirstResultExpiresPermanentlyOnTimeoutOrChangedAperture() throws {
        let input = try buffer(.vertical, in: a)
        let reference = try XCTUnwrap(SubjectImage(input, time: 1, aperture: aperture))
        let valid = try XCTUnwrap(SubjectImage(input, time: 1.1, aperture: aperture))
        let stale = try XCTUnwrap(SubjectImage(input, time: 1.201, aperture: aperture))
        let changed = try XCTUnwrap(SubjectImage(input, time: 1.05, aperture: aperture.insetBy(dx: 2, dy: 1)))
        for frame in [stale, changed] {
            // Region selection avoids model inference. Both invalidations precede Vision tracking.
            let tracker = SubjectTracker(.region(a), image: reference)
            XCTAssertTrue(tracker.update(frame).lost)
            XCTAssertTrue(tracker.failed)
            let replay = tracker.update(valid)
            XCTAssertTrue(replay.lost)
            XCTAssertNil(replay.box)
            XCTAssertNil(replay.anchor)
            XCTAssertTrue(replay.contour.isEmpty)
        }
    }

    func testRecoveryUsesStricterMatchAndTrackingNeverRollsTemplateForward() {
        func texture(brighterBy n: Double) -> SubjectPatch {
            SubjectPatch(cells: (0..<64).map { ($0.isMultiple(of: 2) ? 48.0 : 160.0) + n })
        }
        let original = texture(brighterBy: 0), middle = texture(brighterBy: 30), drifted = texture(brighterBy: 60)
        XCTAssertTrue(original.matches(middle, recovery: false))
        XCTAssertFalse(original.matches(middle, recovery: true))
        XCTAssertTrue(middle.matches(drifted, recovery: false))
        var subject = SubjectIdentity(original: original, box: a, time: 1)
        XCTAssertTrue(subject.accept(a, patch: middle, confidence: 0.99, at: 1.05, redetected: false))
        XCTAssertFalse(subject.accept(a, patch: drifted, confidence: 0.99, at: 1.1, redetected: false))
        XCTAssertEqual(subject.time, 1.05)
        XCTAssertTrue(subject.hidden)
    }
}
