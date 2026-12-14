import AVKit
import XCTest
@testable import ViewFinder

final class PhotoLayoutTests: XCTestCase {
    private let window = CGSize(width: 390, height: 780)

    private func layout(_ host: UIInterfaceOrientation, _ physical: CGFloat, front: Bool = false) -> PhotoLayout? {
        PhotoLayout.resolve(interface: host, capture: physical) { axis in
            switch axis {
            case .portrait: return 90
            case .landscapeRight: return front ? 180 : 0
            case .landscapeLeft: return front ? 0 : 180
            case .portraitUpsideDown: return 270
            default: return .nan
            }
        }
    }

    func testPortraitLockAllowsBothLandscapeSidesWithoutChangingTheWindow() throws {
        for (angle, rotation) in [(0.0, 90), (180.0, -90)] {
            let result = try XCTUnwrap(layout(.portrait, angle))
            XCTAssertEqual(result.degrees, rotation)
            XCTAssertEqual(result.canvas(in: window), CGSize(width: 780, height: 390))
        }
        XCTAssertEqual(layout(.portrait, 270)?.degrees, 180)
        XCTAssertEqual(layout(.portrait, 270)?.canvas(in: window), window)
    }

    func testUnlockedWindowTakesOverWithoutAnAdditionalRotation() {
        XCTAssertEqual(layout(.landscapeRight, 0)?.degrees, 0)
        XCTAssertEqual(layout(.landscapeLeft, 180)?.degrees, 0)
        XCTAssertEqual(layout(.portrait, 90)?.degrees, 0)
        XCTAssertEqual(layout(.landscapeRight, 180)?.degrees, 180)
        XCTAssertEqual(layout(.landscapeLeft, 90)?.degrees, 90)
        XCTAssertEqual(layout(.landscapeRight, 90)?.degrees, -90)
    }

    func testCameraSpecificRotationDoesNotDoubleMirrorFrontCamera() {
        XCTAssertEqual(layout(.portrait, 180, front: true)?.degrees, 90)
        XCTAssertEqual(layout(.portrait, 0, front: true)?.degrees, -90)
        XCTAssertEqual(layout(.landscapeLeft, 360, front: true)?.degrees, 0)
        XCTAssertEqual(layout(.portrait, 360)?.degrees, 90)
    }

    func testAmbiguousOrNonCardinalOrientationCannotRotateTheLayout() {
        XCTAssertNil(PhotoLayout.resolve(interface: .portrait, capture: 0) { _ in 0 })
        XCTAssertNil(layout(.unknown, 90))
        XCTAssertNil(layout(.portrait, 43))
        XCTAssertNil(layout(.portrait, .nan))
    }

    func testCompensationIsPhotoOnlyAndInactiveInTheLandingScreen() {
        var state = CameraState()
        state.photoLayout = PhotoLayout(degrees: 90)
        XCTAssertFalse(state.effectiveLayout.swapsAxes)
        state.isRunning = true
        XCTAssertTrue(state.effectiveLayout.swapsAxes)
        state.mode = .video
        XCTAssertFalse(state.effectiveLayout.swapsAxes)
    }

    func testHardwarePressFiresOnceAndCancellationDoesNotShoot() throws {
        guard #available(iOS 17.2, *) else { throw XCTSkip("No hardware event API") }
        var press = PhotoPress()
        XCTAssertFalse(press.consume(.ended, enabled: true))
        XCTAssertFalse(press.consume(.began, enabled: true))
        XCTAssertTrue(press.consume(.ended, enabled: true))
        XCTAssertFalse(press.consume(.ended, enabled: true))
        XCTAssertFalse(press.consume(.began, enabled: true))
        XCTAssertFalse(press.consume(.cancelled, enabled: true))
        XCTAssertFalse(press.consume(.ended, enabled: true))
        XCTAssertFalse(press.consume(.began, enabled: true))
        XCTAssertFalse(press.consume(.ended, enabled: false))
        XCTAssertFalse(press.consume(.ended, enabled: true))
    }
}
