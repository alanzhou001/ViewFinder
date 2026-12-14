import AVFoundation
import UIKit
import XCTest
@testable import ViewFinder

final class ZoomTests: XCTestCase {
    private let wide = CameraLens(id: "wide", title: "主摄", isFront: false)
    private let ultra = CameraLens(id: "ultra", title: "超广角", isFront: false)
    private let tele = CameraLens(id: "tele", title: "长焦", isFront: false)

    private func sample(teleBase: Double = 4, maxZoom: Double = 6) -> CameraState {
        var state = CameraState()
        state.isRunning = true
        state.configurationID = 42
        state.lens = wide
        state.photoFormats = [.heic]
        state.zoomSources = [(ultra, 0.5), (wide, 1), (tele, teleBase)].map { lens, base in
            ZoomSource(lens: lens, base: base, range: 1...maxZoom, secondary: [], relativeOnly: false)
        }
        return state
    }

    func testSystemScaleUsesConstituentOrderAndOS17WideReference() {
        let ids = [ultra.id, wide.id, tele.id]
        for multiplier: Double? in [nil, 0.5] {
            let bases = ZoomSource.displayBases(ids: ids, switches: [2, 8], wide: wide.id, multiplier: multiplier)
            XCTAssertEqual(bases, ["ultra": 0.5, "wide": 1, "tele": 4])
        }
        let custom = ZoomSource.displayBases(ids: ids, switches: [2, 8], wide: wide.id, multiplier: 0.6)
        XCTAssertEqual(custom[wide.id], 1.2)
        XCTAssertEqual(custom[tele.id], 4.8)
    }

    func testMalformedOpticalMappingDoesNotMakeUpALens() {
        for switches: [Double] in [[], [2], [2, 2], [4, 2], [0, 6], [2, .infinity], [2, .nan]] {
            XCTAssertTrue(ZoomSource.displayBases(ids: ["a", "w", "t"], switches: switches,
                                                 wide: "w", multiplier: 0.5).isEmpty)
        }
        XCTAssertTrue(ZoomSource.displayBases(ids: ["a", "a"], switches: [2], wide: "a", multiplier: 1).isEmpty)
        XCTAssertTrue(ZoomSource.displayBases(ids: ["a", "b"], switches: [2], wide: "w", multiplier: 1).isEmpty)
        XCTAssertTrue(ZoomSource.displayBases(ids: ["w", "b"], switches: [2], wide: "w", multiplier: .nan).isEmpty)
    }

    func testOpticalLensAndCropsRemainDistinctAtTheSameDisplayedScale() {
        var state = sample()
        let options = state.zoomOptions
        XCTAssertEqual(options.map(\.lens), [ultra, wide, wide, tele, tele])
        XCTAssertEqual(options.map(\.factor), [1, 1, 2, 1, 2])
        XCTAssertEqual(options.map(\.subtitle), ["超广角", "主摄", "主摄裁切", "长焦", "长焦裁切"])
        XCTAssertEqual(options.filter(\.isSelected).map(\.lens), [wide])
        XCTAssertTrue(options[2].detail.contains("主摄") && options[2].detail.contains("裁切"))
        XCTAssertTrue(options[4].detail.contains("长焦") && options[4].detail.contains("裁切"))
        state.zoomFactor = 4
        XCTAssertEqual(state.displayZoomFactor, 4)
        XCTAssertFalse(state.zoomOptions.contains(where: \.isSelected))
        state.lens = tele
        state.zoomFactor = 1
        XCTAssertEqual(state.displayZoomFactor, 4)
        XCTAssertEqual(state.zoomOptions.filter(\.isSelected).map(\.lens), [tele])
    }

    func testCrossLensSizeConflictDisablesOnlyThatLensAndNeverChangesThePhoto() {
        var state = sample()
        let small = PhotoSize(CMVideoDimensions(width: 4032, height: 3024))
        let large = PhotoSize(CMVideoDimensions(width: 8064, height: 6048))
        state.photoSize = large
        state.zoomSources[2].supportedSizes = [small]
        XCTAssertEqual(state.zoomOptions.filter(\.isEnabled).map(\.lens), [ultra, wide, wide])
        XCTAssertEqual(state.photoSize, large)
        XCTAssertTrue(state.zoomOptions.filter { $0.lens == tele }.allSatisfy { $0.reason != nil })
        state.photoSize = small
        XCTAssertTrue(state.zoomOptions.allSatisfy(\.isEnabled))
    }

    func testOtherHardwareAndLimitedRangesExposeOnlySupportedValues() {
        let state = sample(teleBase: 3, maxZoom: 1)
        XCTAssertEqual(state.zoomOptions.map(\.lens), [ultra, wide, tele])
        XCTAssertTrue(state.zoomOptions.allSatisfy { $0.factor == 1 })
        XCTAssertNil(state.zoomRange)
        var local = sample()
        local.zoomSources = [.init(lens: wide, base: 1, range: 1...1.8, secondary: [], relativeOnly: true)]
        XCTAssertEqual(local.zoomOptions.map(\.lens), [wide])
        XCTAssertTrue(local.zoomOptions.first?.detail.contains("当前镜头") == true)
    }

    func testPinchIsRelativeClampedAndInvalidatedByConfigurationChanges() throws {
        var state = sample()
        state.zoomFactor = 2
        let option = try XCTUnwrap(state.zoomOptions.first)
        let pinch = try XCTUnwrap(ZoomGesture(state: state))
        XCTAssertEqual(pinch.target(by: 0.01), 1)
        XCTAssertEqual(pinch.target(by: 1.5), 3)
        XCTAssertEqual(pinch.target(by: 100), 6)
        XCTAssertEqual(state.lens, wide)
        for scale: Double in [0, -1, .nan, .infinity, .greatestFiniteMagnitude] {
            XCTAssertNil(pinch.target(by: scale))
        }
        state.configurationID += 1
        XCTAssertFalse(pinch.matches(state, continuing: false))
        XCTAssertFalse(state.zoomOptions.contains(option))
    }

    func testBayerRAWProhibitsAllCropsWithoutDisablingNativeLenses() {
        var state = sample()
        for format in [PhotoFormat.raw, .rawHEIC, .rawJPEG] {
            state.photoFormat = format
            XCTAssertNil(state.zoomRange)
            XCTAssertEqual(state.zoomOptions.filter(\.isEnabled).map(\.lens), [ultra, wide, tele])
            XCTAssertTrue(state.zoomOptions.filter { !$0.isEnabled }.allSatisfy { $0.reason != nil })
            XCTAssertNil(ZoomGesture(state: state))
        }
        XCTAssertFalse(PhotoFormat.proRAW.requiresUnzoomedSensor)
    }

    func testLocksPermissionsAndInFlightCaptureBlockZoom() {
        for flag in [\CameraState.exposureLocked, \.whiteBalanceLocked, \.focusLocked,
                     \.permissionDenied, \.isRecording, \.photoInFlight, \.isBusy] {
            var state = sample()
            state[keyPath: flag] = true
            XCTAssertNil(state.zoomRange)
            XCTAssertFalse(state.zoomOptions.contains(where: \.isEnabled))
            XCTAssertNil(ZoomGesture(state: state))
        }
        var video = sample()
        video.mode = .video
        XCTAssertNil(video.zoomRange)
        XCTAssertTrue(video.zoomOptions.isEmpty)
    }

    func testLandscapeSidesAndLockedInterfaceNeverConflateCaptureWithPreview() {
        XCTAssertEqual(UIInterfaceOrientation.landscapeLeft.cameraOrientation, .landscapeLeft)
        XCTAssertEqual(UIInterfaceOrientation.landscapeRight.cameraOrientation, .landscapeRight)
        XCTAssertEqual(UIInterfaceOrientation.portrait.cameraOrientation, .portrait)
        XCTAssertEqual(UIInterfaceOrientation.portraitUpsideDown.cameraOrientation, .portraitUpsideDown)
        var state = sample()
        state.rotationAngle = 90
        for angle: CGFloat in [0, 180, 270] {
            state.captureRotationAngle = angle
            XCTAssertFalse(state.photoDirectionMatchesPreview)
            XCTAssertTrue(state.canCapture)
        }
        state.captureRotationAngle = 90
        XCTAssertTrue(state.photoDirectionMatchesPreview)
        state.rotationAngle = 0
        state.captureRotationAngle = 360
        XCTAssertTrue(state.photoDirectionMatchesPreview)
    }
}

extension ZoomTests {
    func testContinuousScaleAlwaysUsesTheInitialReadbackIncludingTheLastEvent() throws {
        var state = sample()
        state.zoomFactor = 2
        let pinch = try XCTUnwrap(ZoomGesture(state: state))
        XCTAssertEqual(pinch.target(by: 1.25), 2.5)
        state.zoomFactor = 2.499
        state.configurationID &+= 1
        state.canAnalyze = false
        XCTAssertTrue(pinch.matches(state, continuing: true))
        XCTAssertEqual(pinch.target(by: 2), 4)
        XCTAssertEqual(pinch.target(by: 3.5), 6)
        XCTAssertEqual(pinch.target(by: 1.25), 2.5)
        XCTAssertEqual(pinch.target(by: 0.1), 1)
        XCTAssertEqual(pinch.target(by: 1), 2)
        for bad: Double in [.nan, .infinity, -.infinity, 0, -1, .greatestFiniteMagnitude] {
            XCTAssertNil(pinch.target(by: bad))
        }
        pinch.close()
        XCTAssertFalse(pinch.matches(state, continuing: true))
        let next = try XCTUnwrap(ZoomGesture(state: state))
        XCTAssertEqual(try XCTUnwrap(next.target(by: 1.5)), 3.7485, accuracy: 1e-9)
    }

    func testOnlyOnePendingZoomSampleAndFinalValueCannotBeOverwritten() throws {
        let pinch = try XCTUnwrap(ZoomGesture(state: sample()))
        XCTAssertTrue(pinch.offer(1.2, hardware: false, ended: false))
        for index in 1...500 {
            XCTAssertFalse(pinch.offer(1 + Double(index) / 500, hardware: false, ended: false))
        }
        XCTAssertEqual(pinch.take()?.factor, 2)
        XCTAssertNil(pinch.take())
        XCTAssertTrue(pinch.offer(2.2, hardware: false, ended: false))
        XCTAssertFalse(pinch.offer(1.75, hardware: false, ended: true))
        XCTAssertFalse(pinch.offer(3, hardware: false, ended: false))
        XCTAssertFalse(pinch.close(unlessEnding: true))
        let last = try XCTUnwrap(pinch.take())
        XCTAssertTrue(last.ended)
        XCTAssertEqual(last.factor, 1.75)
        XCTAssertNil(pinch.take())
        XCTAssertFalse(pinch.offer(4, hardware: false, ended: true))
    }

    func testHardwareIdleExpiryCannotEndNewerAbsoluteInput() throws {
        var state = sample()
        state.zoomFactor = 3
        let slider = try XCTUnwrap(ZoomGesture(state: state))
        XCTAssertFalse(slider.offer(0.99, hardware: true, ended: false))
        XCTAssertFalse(slider.offer(.nan, hardware: true, ended: false))
        XCTAssertTrue(slider.offer(4, hardware: true, ended: false))
        let first = try XCTUnwrap(slider.take())
        XCTAssertTrue(slider.offer(1.75, hardware: true, ended: false))
        XCTAssertFalse(slider.close(ifLatest: first.serial))
        let second = try XCTUnwrap(slider.take())
        XCTAssertEqual(second.factor, 1.75)
        XCTAssertTrue(second.hardware)
        XCTAssertTrue(slider.close(ifLatest: second.serial))
        XCTAssertTrue(slider.isFinished)
        XCTAssertFalse(slider.offer(1, hardware: true, ended: false))
    }

    func testGestureIsInvalidatedOnOtherConfigurationsLocksAndPendingPhotos() throws {
        var state = sample()
        let pinch = try XCTUnwrap(ZoomGesture(state: state))
        XCTAssertTrue(pinch.matches(state, continuing: false))
        XCTAssertFalse(pinch.matches(state, continuing: true))
        state.configurationID += 1
        XCTAssertFalse(pinch.matches(state, continuing: false))
        XCTAssertTrue(pinch.matches(state, continuing: true))
        for flag in [\CameraState.exposureLocked, \.whiteBalanceLocked, \.focusLocked,
                     \.permissionDenied, \.isRecording, \.photoInFlight, \.isBusy] {
            var changed = state
            changed[keyPath: flag] = true
            XCTAssertFalse(pinch.matches(changed, continuing: true))
            XCTAssertNil(ZoomGesture(state: changed))
        }
        var switched = state
        switched.lens = tele
        XCTAssertFalse(pinch.matches(switched, continuing: true))
        switched = state
        switched.photoSize = PhotoSize(CMVideoDimensions(width: 4032, height: 3024))
        XCTAssertFalse(pinch.matches(switched, continuing: true))
        switched = state
        switched.photoFormat = .raw
        switched.photoFormats = [.raw]
        XCTAssertNil(ZoomGesture(state: switched))
        switched = state
        switched.mode = .video
        XCTAssertNil(ZoomGesture(state: switched))
        state.configurationID += 1
        XCTAssertFalse(pinch.matches(state, continuing: true))
    }

    func testShutterOrCancellationDropsAnyUnappliedScale() throws {
        let pinch = try XCTUnwrap(ZoomGesture(state: sample()))
        XCTAssertTrue(pinch.offer(2, hardware: false, ended: false))
        XCTAssertTrue(pinch.close())
        XCTAssertNil(pinch.take())
        XCTAssertFalse(pinch.offer(3, hardware: false, ended: true))
        XCTAssertTrue(pinch.isFinished)
    }

    func testFinishingZoomPreservesShutterVersionOnlyUntilAnotherConfigurationChange() throws {
        let engine = CameraEngine()
        engine.state = sample()
        let first = try XCTUnwrap(ZoomGesture(state: engine.state))
        engine.invalidateFrames()
        engine.activeZoom = first
        engine.zoomPreviousVersion = first.configurationID
        engine.finishZoom()
        XCTAssertTrue(first.isFinished)
        XCTAssertNil(engine.activeZoom)
        XCTAssertEqual(engine.state.configurationID, 43)
        XCTAssertEqual(engine.zoomPreviousVersion, 42)
        let second = try XCTUnwrap(ZoomGesture(state: engine.state))
        engine.activeZoom = second
        engine.invalidateFrames()
        XCTAssertTrue(second.isFinished)
        XCTAssertNil(engine.activeZoom)
        XCTAssertNil(engine.zoomPreviousVersion)
        XCTAssertEqual(engine.state.configurationID, 44)
    }

    func testSmallZoomQuantizationIsToleratedWhileNativeRemainsExact() {
        XCTAssertTrue(ZoomSource.matches(2.001, target: 2))
        XCTAssertTrue(ZoomSource.matches(1, target: 1))
        XCTAssertFalse(ZoomSource.matches(1.000001, target: 1))
        XCTAssertFalse(ZoomSource.matches(1.1, target: 1.8))
        XCTAssertFalse(ZoomSource.matches(.nan, target: 2))
        XCTAssertFalse(ZoomSource.matches(2, target: .infinity))
        var telephoto = sample()
        telephoto.lens = tele
        telephoto.zoomFactor = 2.004
        XCTAssertTrue(ZoomSource.matches(telephoto.zoomFactor, target: 2))
        XCTAssertFalse(telephoto.zoomOptions.contains(where: \.isSelected))
        XCTAssertEqual(ZoomSource.label(telephoto.displayZoomFactor), ZoomSource.label(8.016))
    }
}
