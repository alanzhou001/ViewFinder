import AVFoundation
import XCTest
@testable import ViewFinder

final class CameraTests: XCTestCase {
    private var baseline: MovieProfile {
        MovieProfile(width: 1920, height: 1080, fps: 30, color: .standard)
    }

    private func videoState() -> CameraState {
        var state = CameraState()
        state.isRunning = true
        state.mode = .video
        state.movieProfile = baseline
        state.movieProfiles = [baseline]
        let codec = MovieCodec(type: .hevc)
        state.movieCodec = codec
        state.movieCodecs = [codec]
        return state
    }

    func testAudioRequiresConnectedMicrophoneOrExplicitMute() {
        var state = videoState()
        XCTAssertFalse(state.canCapture)
        state.hasAudioInput = true
        XCTAssertTrue(state.canCapture)
        state.isMuted = true
        XCTAssertFalse(state.canCapture)
        state.hasAudioInput = false
        XCTAssertTrue(state.canCapture)
        state.isRecording = true
        XCTAssertFalse(state.canCapture)
    }

    func testStaleVideoProfileOrCodecBlocksRecording() {
        var state = videoState()
        state.hasAudioInput = true
        state.movieCodecs = [MovieCodec(type: .h264)]
        XCTAssertFalse(state.canCapture)
        state.movieCodec = MovieCodec(type: .h264)
        XCTAssertTrue(state.canCapture)
        state.movieProfiles = []
        XCTAssertFalse(state.canCapture)
    }

    func testPhotoRequiresAnAvailableFormatAndIndependentCameraPermission() {
        var state = CameraState()
        state.photoFormats = [.jpeg]
        state.isRunning = true
        XCTAssertFalse(state.canCapture)
        state.photoFormat = .jpeg
        XCTAssertTrue(state.canCapture)
        state.permissionDenied = true
        XCTAssertFalse(state.canCapture)
    }

    func testMovieCandidatesKeepFractionalTimeAndUnderlyingFormatIdentity() {
        let fractional = MovieProfile(width: 1920, height: 1080, fps: 30, color: .standard, fractional: true)
        let other = MovieProfile(width: 1920, height: 1080, fps: 30, color: .standard, formatIndex: 2)
        XCTAssertEqual(Set([baseline.id, fractional.id, other.id]).count, 3)
        XCTAssertEqual(fractional.frameRate, 30_000.0 / 1001, accuracy: 0.000001)
        XCTAssertTrue(baseline.isBaseline)
        XCTAssertFalse(fractional.isBaseline)
        XCTAssertFalse(MovieProfile(width: 1920, height: 1080, fps: 30, color: .log).isBaseline)
    }

    func testLensChangeMatchesEquivalentFormatOnlyAcrossDifferentLocalIndices() {
        let replacement = MovieProfile(width: 1920, height: 1080, fps: 30, color: .standard, formatIndex: 9)
        let candidates = [
            MovieProfile(width: 1920, height: 1080, fps: 30, color: .log),
            MovieProfile(width: 1920, height: 1080, fps: 30, color: .standard, fractional: true),
            MovieProfile(width: 1920, height: 1080, fps: 30, color: .standard, pixelFormat: 7),
            MovieProfile(width: 1920, height: 1080, fps: 30, color: .standard, sampling: .yuv422)
        ]
        XCTAssertNil(baseline.match(in: candidates))
        XCTAssertEqual(baseline.match(in: candidates + [replacement]), replacement)
        XCTAssertEqual(baseline.match(in: [replacement, baseline]), baseline)
    }

    func testRawAndProcessedRequestsRemainDistinct() {
        XCTAssertNil(PhotoFormat.raw.processedCodec)
        XCTAssertTrue(PhotoFormat.proRAWHEIC.isProRAW)
        XCTAssertTrue(PhotoFormat.rawJPEG.hasRAW)
        XCTAssertFalse(PhotoFormat.rawJPEG.isProRAW)
        XCTAssertEqual(PhotoFormat.rawJPEG.processedCodec, .jpeg)
        XCTAssertEqual(PhotoFormat.proRAWHEIC.processedCodec, .hevc)
    }

    func testCapabilityReportOmitsLensIdentifierAndInactiveFormats() {
        var state = videoState()
        state.lens = CameraLens(id: "private-identifier", title: "主摄", isFront: false)
        state.photoFormats = [.proRAW]
        XCTAssertTrue(state.capabilityReport.contains("主摄"))
        XCTAssertFalse(state.capabilityReport.contains("private-identifier"))
        XCTAssertFalse(state.capabilityReport.contains("ProRAW"))
    }

    func testLockAndRecordingRejectGraphChangesBeforeHardwareAccess() {
        let engine = CameraEngine()
        engine.state.isRunning = true
        engine.state.focusLocked = true
        XCTAssertThrowsError(try engine.change { $0.mode = .video })
        engine.state.focusLocked = false
        engine.recordingID = UUID()
        XCTAssertThrowsError(try engine.change { $0.mode = .video })
        XCTAssertEqual(engine.state.mode, .photo)
    }

    func testRetainedLocksRequireOriginalValuesAndIndependentModes() {
        var original = CameraState()
        original.exposureLocked = true
        original.whiteBalanceLocked = true
        original.iso = 320
        original.whiteBalanceTemperature = 5200
        var live = original
        live.focusPosition = 0.8
        XCTAssertTrue(live.retainsLocks(of: original))
        live.iso = 640
        XCTAssertFalse(live.retainsLocks(of: original))
        live.iso = original.iso
        live.whiteBalanceLocked = false
        XCTAssertFalse(live.retainsLocks(of: original))
    }

    func testLostLocksSurviveRetryAndRequireAnExplicitCurrentReset() throws {
        let engine = CameraEngine()
        var previous = CameraState()
        previous.exposureLocked = true
        previous.isManual = true
        previous.iso = 640
        previous.shutter = 1.0 / 125
        previous.focusLocked = true
        previous.focusPosition = 0.4
        previous.whiteBalanceLocked = true
        previous.whiteBalanceTemperature = 4800
        engine.state.configurationID = 7
        engine.state.isRunning = true
        XCTAssertThrowsError(try engine.verifyRestoredLocks(previous))
        XCTAssertFalse(engine.state.isRunning)
        XCTAssertTrue(engine.state.retainsLocks(of: previous))
        XCTAssertEqual(engine.state.configurationID, 7)
        XCTAssertThrowsError(try engine.start())
        XCTAssertThrowsError(try engine.adjust(.reset, version: 6))
        XCTAssertThrowsError(try engine.adjust(.reset, version: 7, permit: SuggestionPermit(sampledAt: FrameSample.now)))
        XCTAssertTrue(engine.state.retainsLocks(of: previous))
        try engine.adjust(.reset, version: 7)
        XCTAssertFalse(engine.state.hasParameterLock)
        XCTAssertEqual(engine.lockRecovery, .resetOnStart)
        try engine.verifyRestoredLocks(engine.state)
        XCTAssertEqual(engine.lockRecovery, .normal)
    }

    func testFailedHardwareResetStaysBlockedUntilUserTriesAgain() {
        let engine = CameraEngine()
        engine.lockRecovery = .resetOnStart
        engine.state.focusLocked = true
        XCTAssertThrowsError(try engine.verifyRestoredLocks(CameraState()))
        XCTAssertTrue(engine.state.focusLocked)
        XCTAssertEqual(engine.lockRecovery, .awaitingReset)
        XCTAssertThrowsError(try engine.start())
    }

    func testLockedExposureAlwaysPrioritizesSpeedEvenForProcessedImages() {
        for format in [PhotoFormat.jpeg, .heic, .proRAW, .proRAWHEIC, .proRAWJPEG] {
            XCTAssertEqual(format.quality(exposureMode: .custom, exposureLocked: false), .speed)
            XCTAssertEqual(format.quality(exposureMode: .locked, exposureLocked: false), .speed)
            XCTAssertEqual(format.quality(exposureMode: .continuousAutoExposure, exposureLocked: true), .speed)
            XCTAssertEqual(format.quality(exposureMode: .continuousAutoExposure, exposureLocked: false), .balanced)
        }
        for format in [PhotoFormat.raw, .rawHEIC, .rawJPEG] {
            XCTAssertEqual(format.quality(exposureMode: .continuousAutoExposure, exposureLocked: false), .speed)
        }
    }

    func testRotationDuringRecordingInvalidatesOldFramesWithoutStoppingTake() throws {
        let engine = CameraEngine()
        engine.recordingID = UUID()
        engine.state.isRunning = true
        engine.state.isRecording = true
        engine.state.canAnalyze = true
        let version = engine.state.configurationID
        try engine.rotate(to: .landscapeLeft)
        XCTAssertGreaterThan(engine.state.configurationID, version)
        XCTAssertFalse(engine.state.canAnalyze)
        XCTAssertTrue(engine.rotationPending)
        XCTAssertTrue(engine.state.isRecording)
        XCTAssertFalse(engine.stopRequested)
    }

    @MainActor
    func testIdleHandoffReturnsOnMainWithNoAttachedInputs() async {
        let controller = CameraController()
        await withCheckedContinuation { done in
            controller.stopForHandoff {
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertFalse(controller.session.isRunning)
                XCTAssertTrue(controller.session.inputs.isEmpty)
                done.resume()
            }
        }
    }
}
