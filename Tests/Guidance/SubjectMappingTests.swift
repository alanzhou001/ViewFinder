import XCTest
@testable import ViewFinder

final class SubjectMappingTests: XCTestCase {
    private let landscape = CGSize(width: 1920, height: 1080)
    private let screen = CGSize(width: 400, height: 300)

    func testP1P2RotatedAndMirroredPointsInViewLocalCoordinates() throws {
        let upright = try XCTUnwrap(PreviewMapping(source: .init(width: 1080, height: 1920),
                                                  viewport: .init(width: 300, height: 400), mirrored: true))
        let p = try XCTUnwrap(upright.source(.init(x: 225, y: 120)))
        XCTAssertEqual(p.x, 0.25, accuracy: 1e-8)
        XCTAssertEqual(p.y, 0.35, accuracy: 1e-8)
        let sideways = try XCTUnwrap(PreviewMapping(source: landscape, viewport: screen, mirrored: true))
        let q = sideways.display(CGPoint(x: 1 - p.y, y: p.x))
        XCTAssertEqual(q.x, 120, accuracy: 1e-8)
        XCTAssertEqual(q.y, 75, accuracy: 1e-8)
        XCTAssertNil(sideways.source(.init(x: -5, y: 75)))
        XCTAssertNil(sideways.source(.init(x: 405, y: 75)))
        XCTAssertNil(sideways.source(.init(x: CGFloat.infinity, y: 75)))
    }

    func testP3GridTimingAndCropsAllUseVisibleImage() throws {
        for mirror in [false, true] {
            let map = try XCTUnwrap(PreviewMapping(source: landscape, viewport: screen, mirrored: mirror))
            let seed = CGPoint(x: 0.375, y: 0.5)
            let subject = CGRect(x: 0.35, y: 0.42, width: 0.1, height: 0.15)
            let point = map.composition(seed)
            XCTAssertEqual(map.visible.minX, 0.125, accuracy: 1e-8)
            XCTAssertEqual(map.visible.width, 0.75, accuracy: 1e-8)
            XCTAssertEqual(point.x, 1.0 / 3, accuracy: 1e-8)
            let grid = map.displayTarget(.init(x: FramingTarget.left.x, y: 0.5))
            XCTAssertEqual(grid.x, mirror ? 800.0 / 3 : 400.0 / 3, accuracy: 1e-8)
            XCTAssertEqual(map.display(seed).x, grid.x, accuracy: 1e-8)
            var timing = TimingGate()
            XCTAssertTrue(timing.observe(ms: 1000, offset: CGPoint(x: point.x - FramingTarget.left.x, y: point.y - 0.5)))
            let choices = FramingOption.options(for: map.composition(subject), anchor: point)
            XCTAssertEqual(choices.first?.target, .left)
            for option in choices {
                let crop = map.sourceCrop(option.crop)
                XCTAssertTrue(crop.contains(subject))
                XCTAssertTrue(map.visible.insetBy(dx: -1e-8, dy: -1e-8).contains(crop))
                XCTAssertEqual((seed.x - crop.minX) / crop.width, option.target.x, accuracy: 1e-8)
                XCTAssertEqual((seed.y - crop.minY) / crop.height, 0.5, accuracy: 1e-8)
            }
        }
    }

    func testOffAxisPrincipalPointAndAsymmetricCleanAperture() throws {
        for mirror in [false, true] {
            let full = try XCTUnwrap(PreviewMapping(source: landscape, viewport: screen, mirrored: mirror))
            let principal = full.display(CGPoint(x: 990.0 / 1920, y: 525.0 / 1080))
            XCTAssertEqual(principal.x, mirror ? 191.66666667 : 208.33333333, accuracy: 1e-8)
            XCTAssertEqual(principal.y, 145.83333333, accuracy: 1e-8)
            let aperture = CGRect(x: 50, y: 30, width: 1200, height: 900)
            let crop = try XCTUnwrap(PreviewMapping(source: landscape, viewport: screen,
                                                    mirrored: mirror, aperture: aperture))
            let center = try XCTUnwrap(crop.source(.init(x: 200, y: 150)))
            XCTAssertEqual(center.x, 650.0 / 1920, accuracy: 1e-8)
            XCTAssertEqual(center.y, 480.0 / 1080, accuracy: 1e-8)
            let known = crop.display(CGPoint(x: 350.0 / 1920, y: 330.0 / 1080))
            XCTAssertEqual(known.x, mirror ? 300 : 100, accuracy: 1e-8)
            XCTAssertEqual(known.y, 100, accuracy: 1e-8)
        }
        XCTAssertNil(PreviewMapping(source: landscape, viewport: screen, mirrored: false, aperture: .zero))
        XCTAssertNil(PreviewMapping(source: landscape, viewport: screen, mirrored: false,
                                    aperture: CGRect(x: 1, y: 0, width: 1920, height: 1080)))
    }

    func testCorrectionsFollowTheDetailRatherThanTheBoxCenter() throws {
        let selection = SubjectSelection.refine(seed: .init(x: 0.01, y: 0.99),
                                                include: [.init(x: 0.08, y: 0.95)],
                                                exclude: [.init(x: 0.15, y: 0.9)])
        let base = CGRect(x: 0, y: 0.9, width: 0.1, height: 0.1)
        let next = CGRect(x: 0.2, y: 0.4, width: 0.2, height: 0.2)
        guard case let .refine(p, included, excluded) = selection.projected(from: base, to: next) else {
            return XCTFail("Lost mask corrections")
        }
        XCTAssertEqual(p.x, 0.22, accuracy: 1e-8)
        XCTAssertEqual(p.y, 0.58, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(included.first).x, 0.36, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(excluded.first).x, 0.5, accuracy: 1e-8)
    }

    func testWeakVisionEvidenceCanOnlyHoldAnUnchangedDistinctiveRegion() {
        let box = CGRect(x: 0.42, y: 0.43, width: 0.14, height: 0.14)
        var cells = (0..<64).map { $0 % 8 < 4 ? 52.0 : 170.0 }
        let original = SubjectPatch(cells: cells)
        var subject = SubjectIdentity(original: original, box: box, time: 1)
        let proposal = CGRect(x: 0.4168, y: 0.4303, width: 0.1362, height: 0.1423)
        XCTAssertTrue(subject.confirmStationary(proposal: proposal, confidence: 0.424, patch: original, at: 1.05))
        XCTAssertEqual(subject.box, box)
        cells.swapAt(27, 28)
        XCTAssertFalse(subject.confirmStationary(proposal: proposal, confidence: 0.424,
                                                patch: SubjectPatch(cells: cells), at: 1.1))
        XCTAssertFalse(subject.confirmStationary(proposal: proposal.offsetBy(dx: 0.06, dy: 0),
                                                confidence: 0.424, patch: original, at: 1.1))
        subject.hide()
        XCTAssertFalse(subject.confirmStationary(proposal: box, confidence: 0.424, patch: original, at: 1.1))
    }

    func testAHighGlobalScoreDoesNotHideALocalSwapOnRecovery() {
        var cells = (0..<64).map { $0 % 8 < 4 ? 52.0 : 170.0 }
        let a = SubjectPatch(cells: cells)
        cells.swapAt(27, 28)
        XCTAssertFalse(a.matches(SubjectPatch(cells: cells), recovery: true))
    }
}
