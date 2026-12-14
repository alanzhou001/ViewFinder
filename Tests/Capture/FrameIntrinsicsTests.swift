import AVFoundation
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
                        type: OSType = kCVPixelFormatType_32BGRA) throws -> CMSampleBuffer {
        var image: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 64, 48, type, nil, &image), kCVReturnSuccess)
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
            presentationTimeStamp: CMTime(value: 10, timescale: 1), decodeTimeStamp: .invalid)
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
