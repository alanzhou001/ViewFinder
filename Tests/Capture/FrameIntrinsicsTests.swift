import AVFoundation
import Observation
import simd
import XCTest
@testable import ViewFinder

final class FrameIntrinsicsTests: XCTestCase {
    private func ready() -> CameraState {
        var state = CameraState()
        state.isRunning = true
        state.canAnalyze = true
        state.configurationID = 12
        state.lens = CameraLens(id: "test-lens", title: "主摄", isFront: false)
        state.photoMetadata = PhotoMetadataStatus(intrinsicsSupported: true, intrinsicsEnabled: true)
        return state
    }

    private let matrix = simd_float3x3(columns: (.init(80, 0, 0), .init(0, 81, 0), .init(31, 22, 1)))
    private let size = CGSize(width: 64, height: 48)

    private func sample(_ data: Data? = nil, crop: Bool = false, nonSquare: Bool = false,
                        type: OSType = kCVPixelFormatType_32BGRA, width: Int = 64, height: Int = 48,
                        at time: CMTime = CMTime(value: 10, timescale: 1)) throws -> CMSampleBuffer {
        var image: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, width, height, type, nil, &image), kCVReturnSuccess)
        let pixel = try XCTUnwrap(image)
        if crop {
            let aperture: [CFString: NSNumber] = [
                kCVImageBufferCleanApertureWidthKey: 48,
                kCVImageBufferCleanApertureHeightKey: 32,
                kCVImageBufferCleanApertureHorizontalOffsetKey: 0,
                kCVImageBufferCleanApertureVerticalOffsetKey: 0
            ]
            CVBufferSetAttachment(pixel, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldPropagate)
        }
        if nonSquare {
            let ratio: [CFString: NSNumber] = [
                kCVImageBufferPixelAspectRatioHorizontalSpacingKey: 2,
                kCVImageBufferPixelAspectRatioVerticalSpacingKey: 1
            ]
            CVBufferSetAttachment(pixel, kCVImageBufferPixelAspectRatioKey, ratio as CFDictionary, .shouldPropagate)
        }
        var description: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: pixel, formatDescriptionOut: &description
        ), noErr)
        var timing = CMSampleTimingInfo(duration: .invalid,
            presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: pixel, formatDescription: try XCTUnwrap(description),
            sampleTiming: &timing, sampleBufferOut: &buffer
        ), noErr)
        let sample = try XCTUnwrap(buffer)
        if let data {
            CMSetAttachment(sample, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                            value: data as CFData, attachmentMode: kCMAttachmentMode_ShouldPropagate)
        }
        return sample
    }

    private func bytes(_ value: simd_float3x3) -> Data { withUnsafeBytes(of: value) { Data($0) } }

    // One static textured scene at two resolutions. Each thumbnail pixel
    // corresponds to a 2×2 block in the unmirrored analysis buffer.
    private func calibrationPair(_ state: CameraState, at time: Double? = nil, shift: Int = 0) throws -> (FrameSample, CGImage) {
        let w = 192, h = 144
        var seed: UInt32 = 17
        let luma: [UInt8] = (0..<(w * h)).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return UInt8(seed >> 24)
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(luma) as CFData))
        let photo = try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8,
                                         bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: [], provider: provider, decode: nil,
                                         shouldInterpolate: false, intent: .defaultIntent))
        let cameraK = simd_float3x3(columns: (.init(400, 0, 0), .init(0, 400, 0), .init(192, 144, 1)))
        let input = try sample(bytes(cameraK), width: 2 * w, height: 2 * h, at: time.map { CMTime(seconds: $0, preferredTimescale: 1_000) } ??
                               CMClockGetTime(CMClockGetHostTimeClock()))
        let image = try XCTUnwrap(CMSampleBufferGetImageBuffer(input))
        do {
            XCTAssertEqual(CVPixelBufferLockBaseAddress(image, []), kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(image, []) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(image))
            for y in 0..<(2 * h) {
                let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt32.self)
                for x in 0..<(2 * w) {
                    row[x] = 0xff000000 | (UInt32(luma[(y / 2) * w + (x / 2 + shift) % w]) * 0x010101)
                }
            }
        }
        let k = try XCTUnwrap(FrameIntrinsics.read(input, state: state, now: time ?? FrameSample.now))
        let aperture = try XCTUnwrap(FrameIntrinsics.aperture(input))
        let reference = try XCTUnwrap(SubjectImage(image, time: k.sampleTime, aperture: aperture))
        return (FrameSample(time: k.sampleTime, size: k.size, lost: false, light: SignalMeter().metrics,
                            zebra: [], thumbnail: nil, aperture: aperture, intrinsics: k, reference: reference), photo)
    }

    @MainActor private func compare(_ shot: CalibrationShot, image: CGImage, time: Double,
                                    assistant: PhotoCalibration, request: Int64 = 27) async {
        let recorded = expectation(description: "Photo comparison returned to the main actor")
        withObservationTracking { _ = assistant.history } onChange: { recorded.fulfill() }
        shot.compare(image, requestID: request, time: time)
        await fulfillment(of: [recorded], timeout: 3)
    }

    @MainActor func testCalibrationRequiresCurrentFrameAndAUniqueTimedPhoto() async throws {
        var state = ready()
        state.photoSize = PhotoSize(.init(width: 4032, height: 3024))
        let assistant = PhotoCalibration()
        let (frame, photo) = try calibrationPair(state)
        let viewport = frame.size
        XCTAssertNil(assistant.prepare(frame, state: state, viewport: viewport))
        assistant.enabled = true
        assistant.update(frame, state: state, viewport: viewport, task: UUID(), aim: .init(x: 0.5, y: 0.5),
                         motionAllowed: false, tracking: false)
        let shot = try XCTUnwrap(assistant.prepare(frame, state: state, viewport: viewport))
        XCTAssertEqual(shot.size, state.photoSize)
        var missing = frame
        missing.reference = nil
        XCTAssertNil(assistant.prepare(missing, state: state, viewport: viewport))
        XCTAssertNil(assistant.prepare(frame, state: state, viewport: .init(width: 300, height: 300)))
        state.isZooming = true
        XCTAssertNil(assistant.prepare(frame, state: state, viewport: viewport))
        state.isZooming = false
        await compare(shot, image: photo, time: frame.time + 0.03, assistant: assistant)
        XCTAssertEqual(assistant.verification.validShots, 1)
        XCTAssertEqual(assistant.verification.bound, 0, accuracy: 1e-6)
        XCTAssertFalse(assistant.report.contains("test-lens"))
        XCTAssertNil(assistant.turn)
        XCTAssertFalse(assistant.aligned)

        let (next, copy) = try calibrationPair(state)
        assistant.update(next, state: state, viewport: viewport, task: UUID(), aim: .init(x: 0.5, y: 0.5),
                         motionAllowed: false, tracking: false)
        XCTAssertNil(assistant.prepare(frame, state: state, viewport: viewport))
        let late = try XCTUnwrap(assistant.prepare(next, state: state, viewport: viewport))
        await compare(late, image: copy, time: next.time + 0.201, assistant: assistant)
        XCTAssertEqual(assistant.verification.validShots, 0)
        await compare(shot, image: photo, time: frame.time, assistant: assistant)
        XCTAssertEqual(assistant.verification.validShots, 0)
    }

    @MainActor func testLatePhotoCannotRevalidateChangedCameraOrViewport() async throws {
        var state = ready()
        state.photoSize = PhotoSize(.init(width: 4032, height: 3024))
        let assistant = PhotoCalibration()
        assistant.enabled = true
        for changeCamera in [true, false] {
            let (frame, photo) = try calibrationPair(state)
            let center = CGPoint(x: 0.5, y: 0.5)
            assistant.update(frame, state: state, viewport: frame.size, task: UUID(), aim: center,
                             motionAllowed: false, tracking: false)
            let shot = try XCTUnwrap(assistant.prepare(frame, state: state, viewport: frame.size))
            if changeCamera { state.configurationID += 1 }
            let (newFrame, _) = try calibrationPair(state)
            let viewport = changeCamera ? frame.size : CGSize(width: 320, height: 240)
            assistant.update(newFrame, state: state, viewport: viewport, task: UUID(), aim: center,
                             motionAllowed: false, tracking: false)
            XCTAssertNotNil(assistant.prepare(newFrame, state: state, viewport: viewport))
            await compare(shot, image: photo, time: frame.time + 0.01, assistant: assistant)
            XCTAssertEqual(assistant.verification.validShots, 0)
            XCTAssertNil(assistant.turn)
            XCTAssertFalse(assistant.aligned)
        }
        assistant.enabled = false
        XCTAssertTrue(assistant.history.isEmpty)
    }

    @MainActor func testVerifiedTurnThenOneAlignmentPulseAndRevocation() async throws {
        var state = ready()
        state.photoSize = PhotoSize(.init(width: 4032, height: 3024))
        var clock = 10.0
        let assistant = PhotoCalibration(now: { clock })
        let task = UUID()
        let aim = CGPoint(x: 0.5, y: 0.5)
        assistant.enabled = true

        // Independent request IDs at a fixed configuration.
        for request in 1...2 {
            clock = 9.0 + Double(request)
            let (frame, photo) = try calibrationPair(state, at: clock)
            assistant.update(frame, state: state, viewport: frame.size, task: task, aim: aim,
                             motionAllowed: true, tracking: false)
            let shot = try XCTUnwrap(assistant.prepare(frame, state: state, viewport: frame.size))
            await compare(shot, image: photo, time: clock + 0.01, assistant: assistant, request: Int64(request))
        }
        XCTAssertEqual(assistant.verification.validShots, 2)
        XCTAssertNil(assistant.turn)

        // Focal length 200 px at the reduced resolution. Move the background
        // left by 6 then 5 pixels, then hold the same texture on the target.
        for tick in 0...9 {
            clock = Double(120 + tick) / 10
            let shift = tick == 0 ? 0 : (tick == 1 ? 6 : 11)
            var (frame, _) = try calibrationPair(state, at: clock, shift: shift)
            let anchor = CGPoint(x: 0.5 + Double(11 - shift) / 192, y: 0.5)
            frame.observation = SubjectObservation(anchor: anchor, partial: tick == 9)
            for j in (tick == 0 ? 0 : 1)...10 {
                let time = Double(1190 + tick * 10 + j) / 100
                let rate = tick <= 1 ? 0.30 : (tick == 2 ? 0.25 : 0)
                assistant.addMotion(PhotoMotion(time: time, right: rate, down: 0, roll: 0, acceleration: 0))
            }
            assistant.update(frame, state: state, viewport: frame.size, task: task, aim: aim,
                             motionAllowed: true, tracking: true)
            await assistant.waitForAnalysis()
            if tick == 1 {
                XCTAssertEqual(assistant.turn?.direction, "右转", assistant.report)
                XCTAssertEqual(try XCTUnwrap(assistant.turn).degrees, 1.4321, accuracy: 0.001)
            } else { XCTAssertNil(assistant.turn, assistant.report) }
            if tick < 5 { XCTAssertFalse(assistant.aligned) }
            if (7...8).contains(tick) { XCTAssertTrue(assistant.aligned, assistant.report) }
            if tick == 9 { XCTAssertFalse(assistant.aligned) }
        }
        XCTAssertEqual(assistant.feedback, 1)
    }

    func testReadsThePaddedColumnMajorMatrixAndBindsItToOneSample() throws {
        let frame = try sample(bytes(matrix))
        let result = try XCTUnwrap(FrameIntrinsics.read(frame, state: ready(), now: 10.1))
        XCTAssertEqual(result.fx, 80)
        XCTAssertEqual(result.fy, 81)
        XCTAssertEqual(result.cx, 31)
        XCTAssertEqual(result.cy, 22)
        XCTAssertEqual(result.size, size)
        XCTAssertEqual(result.normalizedPrincipalPoint.x, 31.0 / 64, accuracy: 1e-9)
        XCTAssertEqual(result.normalizedPrincipalPoint.y, 22.0 / 48, accuracy: 1e-9)
        XCTAssertTrue(result.isCurrent(state: ready(), sampleTime: 10, size: size, now: 10.1))
        XCTAssertFalse(result.isCurrent(state: ready(), sampleTime: 10.01, size: size, now: 10.1))
        XCTAssertFalse(result.isCurrent(state: ready(), sampleTime: 10, size: .init(width: 48, height: 64), now: 10.1))
        XCTAssertFalse(result.report.contains("test-lens"))
    }

    func testNoCarryoverOnAbsentTruncatedPackedOrMisorderedMatrix() throws {
        XCTAssertNil(FrameIntrinsics.read(try sample(), state: ready(), now: 10))
        for malformed in [Data(), Data(count: 36), Data(bytes(matrix).dropLast()), bytes(matrix.transpose)] {
            XCTAssertNil(FrameIntrinsics.read(try sample(malformed), state: ready(), now: 10))
        }
        let sample = try sample(bytes(matrix))
        CMSampleBufferInvalidate(sample)
        XCTAssertNil(FrameIntrinsics.aperture(sample))
        XCTAssertNil(FrameIntrinsics.read(sample, state: ready(), now: 10))
    }

    func testCroppedApertureIsReportedIndependentlyAndNonSquareFramesRejected() throws {
        XCTAssertEqual(FrameIntrinsics.aperture(try sample()), CGRect(origin: .zero, size: size))
        let cropped = try sample(bytes(matrix), crop: true)
        XCTAssertEqual(FrameIntrinsics.aperture(cropped), CGRect(x: 8, y: 8, width: 48, height: 32))
        XCTAssertNil(FrameIntrinsics.read(cropped, state: ready(), now: 10))
        XCTAssertNil(FrameIntrinsics.aperture(try sample(nonSquare: true)))
        XCTAssertNil(FrameIntrinsics.read(try sample(bytes(matrix), type: kCVPixelFormatType_32ARGB),
                                          state: ready(), now: 10))
    }

    func testNoInvalidOrNoncanonicalMatrixPasses() {
        for (column, row, value): (Int, Int, Float) in [
            (0, 0, .nan), (1, 1, 0), (0, 0, -1), (2, 0, .infinity), (2, 1, -1),
            (2, 0, 64), (2, 1, 48), (1, 0, 1), (0, 2, .nan), (2, 2, 0)
        ] {
            var bad = matrix
            bad[column][row] = value
            XCTAssertFalse(FrameIntrinsics.valid(bad, size: size))
        }
    }

    func testRejectsStaleFutureStoppedAndUnsupportedFrames() throws {
        let frame = try sample(bytes(matrix))
        for time in [9.999, 10.201, .nan, .infinity] {
            XCTAssertNil(FrameIntrinsics.read(frame, state: ready(), now: time))
        }
        var state = ready()
        state.photoMetadata.intrinsicsSupported = false
        XCTAssertNil(FrameIntrinsics.read(frame, state: state, now: 10))
        state = ready()
        state.photoMetadata.intrinsicsEnabled = false
        XCTAssertNil(FrameIntrinsics.read(frame, state: state, now: 10))
        state = ready()
        state.isRunning = false
        XCTAssertFalse(state.intrinsicsEnabled)
        XCTAssertNil(FrameIntrinsics.read(frame, state: state, now: 10))
    }

    func testMappingRevokedByIndependentChangesEvenBeforeANewFrameArrives() throws {
        let value = try XCTUnwrap(FrameIntrinsics.read(try sample(bytes(matrix)), state: ready(), now: 10))
        let edits: [(inout CameraState) -> Void] = [
            { $0.configurationID += 1 }, { $0.zoomFactor = 2 }, { $0.mode = .video },
            { $0.isZooming = true }, { $0.canAnalyze = false }, { $0.permissionDenied = true },
            { $0.lens = .init(id: "other", title: "前置", isFront: true) }, { $0.photoFormat = .jpeg },
            { $0.photoSize = PhotoSize(.init(width: 4032, height: 3024)) },
            { $0.photoLayout = .init(degrees: 90) }, { $0.captureRotationAngle = 0 },
            { $0.rotationAngle = 180; $0.captureRotationAngle = 180 }
        ]
        for edit in edits {
            var state = ready()
            edit(&state)
            XCTAssertFalse(value.isCurrent(state: state, sampleTime: 10, size: size, now: 10))
        }
    }
}
