import XCTest
@testable import ViewFinder

final class PhotoHardwareControlTests: XCTestCase {
    private func ready(base: Double = 0.5, range: ClosedRange<Double> = 1...6) -> CameraState {
        let lens = CameraLens(id: "ultra", title: "超广角", isFront: false)
        var state = CameraState()
        state.lens = lens
        state.isRunning = true
        state.photoFormats = [.heic]
        state.zoomSources = [.init(lens: lens, base: base, range: range, secondary: [], relativeOnly: false)]
        return state
    }

    func testDisplayedValueUsesSelectedPhysicalLensEvenAtAnotherLensBase() throws {
        var state = ready()
        let wide = CameraLens(id: "wide", title: "主摄", isFront: false)
        state.zoomSources.append(.init(lens: wide, base: 1, range: 1...8, secondary: [], relativeOnly: false))
        let scale = try XCTUnwrap(HardwareZoomScale(state))
        XCTAssertEqual(scale.displayed, 0.5...3)
        XCTAssertEqual(scale.factor(for: 1, state: state), 2)
        XCTAssertEqual(scale.factor(for: 2.5, state: state), 5)
        state.zoomFactor = 5
        XCTAssertEqual(state.displayZoomFactor, 2.5)
        XCTAssertEqual(scale.factor(for: 1, state: state), 2)
        XCTAssertEqual(state.lens?.id, "ultra")
        state.lens = wide
        XCTAssertNil(scale.factor(for: 1, state: state))
    }

    func testRoundedSliderEndpointsReturnExactPhysicalBounds() throws {
        let state = ready(base: 3.7, range: 1...5.321)
        let scale = try XCTUnwrap(HardwareZoomScale(state))
        XCTAssertEqual(scale.factor(for: scale.displayed.lowerBound, state: state), 1)
        XCTAssertEqual(scale.factor(for: scale.displayed.upperBound, state: state), 5.321)
        let invalid: [Float] = [.nan, .infinity, -.infinity, 0, scale.displayed.lowerBound.nextDown,
                                scale.displayed.upperBound.nextUp]
        for value in invalid { XCTAssertNil(scale.factor(for: value, state: state)) }
    }

    func testUnsupportedModeFrontCameraAndInvalidRangesDoNotConstructSlider() {
        var state = ready()
        state.mode = .video
        XCTAssertNil(HardwareZoomScale(state))
        let front = CameraLens(id: "front", title: "前置", isFront: true)
        state.mode = .photo
        state.lens = front
        state.zoomSources = [.init(lens: front, base: 1, range: 1...3, secondary: [], relativeOnly: true)]
        XCTAssertNil(HardwareZoomScale(state))
        for base: Double in [0, -1, .infinity, .nan, .greatestFiniteMagnitude] {
            XCTAssertNil(HardwareZoomScale(ready(base: base)))
        }
        XCTAssertNil(HardwareZoomScale(ready(range: 1...1)))
        XCTAssertNil(HardwareZoomScale(ready(range: 1...Double(1).nextUp)))
        XCTAssertNil(HardwareZoomScale(ready(range: 1...Double.infinity)))
        XCTAssertNil(HardwareZoomScale(ready(range: 2...4)))
    }

    func testStaleActionCannotBypassLockCaptureFormatOrPermissionChecks() throws {
        let scale = try XCTUnwrap(HardwareZoomScale(ready()))
        for flag in [\CameraState.exposureLocked, \.focusLocked, \.whiteBalanceLocked,
                     \.permissionDenied, \.isBusy, \.photoInFlight, \.isRecording] {
            var state = ready()
            state[keyPath: flag] = true
            XCTAssertNil(scale.factor(for: 1, state: state))
            XCTAssertNil(ZoomGesture(state: state))
        }
        var raw = ready()
        raw.photoFormats = [.rawJPEG]
        raw.photoFormat = .rawJPEG
        XCTAssertNil(scale.factor(for: 1, state: raw))
        var stopped = ready()
        stopped.isRunning = false
        XCTAssertNil(scale.factor(for: 1, state: stopped))
        XCTAssertNil(scale.factor(for: 1, state: ready(base: 1)))
        XCTAssertNil(scale.factor(for: 1, state: ready(range: 1...3)))
    }

    func testAbsoluteSamplesCoalesceAndCannotResumeAcrossExtraConfigurationChange() throws {
        var state = ready()
        let scale = try XCTUnwrap(HardwareZoomScale(state))
        let gesture = try XCTUnwrap(ZoomGesture(state: state))
        XCTAssertTrue(gesture.offer(try XCTUnwrap(scale.factor(for: 1, state: state)), hardware: true, ended: false))
        XCTAssertFalse(gesture.offer(try XCTUnwrap(scale.factor(for: 2, state: state)), hardware: true, ended: false))
        let last = try XCTUnwrap(gesture.take())
        XCTAssertEqual(last.factor, 4)
        XCTAssertTrue(last.hardware)
        XCTAssertNil(gesture.take())
        state.configurationID += 1
        XCTAssertTrue(gesture.matches(state, continuing: true))
        state.configurationID += 1
        XCTAssertFalse(gesture.matches(state, continuing: true))
        gesture.close()
        XCTAssertFalse(gesture.offer(1, hardware: true, ended: false))
    }
}
