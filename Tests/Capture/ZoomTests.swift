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
        XCTAssertEqual(try state.pinchTarget(by: 0.01, configurationID: 42), 1)
        XCTAssertEqual(try state.pinchTarget(by: 1.5, configurationID: 42), 3)
        XCTAssertEqual(try state.pinchTarget(by: 100, configurationID: 42), 6)
        XCTAssertEqual(state.lens, wide)
        for scale: Double in [0, -1, .nan, .infinity, .greatestFiniteMagnitude] {
            XCTAssertThrowsError(try state.pinchTarget(by: scale, configurationID: 42))
        }
        state.configurationID += 1
        XCTAssertThrowsError(try state.pinchTarget(by: 2, configurationID: 42))
        XCTAssertFalse(state.zoomOptions.contains(option))
    }

    func testBayerRAWProhibitsAllCropsWithoutDisablingNativeLenses() {
        var state = sample()
        for format in [PhotoFormat.raw, .rawHEIC, .rawJPEG] {
            state.photoFormat = format
            XCTAssertNil(state.zoomRange)
            XCTAssertEqual(state.zoomOptions.filter(\.isEnabled).map(\.lens), [ultra, wide, tele])
            XCTAssertTrue(state.zoomOptions.filter { !$0.isEnabled }.allSatisfy { $0.reason != nil })
            XCTAssertThrowsError(try state.pinchTarget(by: 2, configurationID: 42))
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
            XCTAssertThrowsError(try state.pinchTarget(by: 2, configurationID: 42))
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
