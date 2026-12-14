import AVFoundation
import XCTest
@testable import ViewFinder

/// Synthetic pixel layouts exercise the validator only. No device, request or asset is created.
final class PhotoDepthTests: XCTestCase {
    private func buffer(_ type: OSType, _ values: [Float]) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 4, 2, type, nil, &result), kCVReturnSuccess)
        let image = try XCTUnwrap(result)
        let status = CVPixelBufferLockBaseAddress(image, [])
        XCTAssertEqual(status, kCVReturnSuccess)
        guard status == kCVReturnSuccess else { return image }
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(image))
        let pitch = CVPixelBufferGetBytesPerRow(image)
        for y in 0..<2 {
            for x in 0..<4 {
                let row = base.advanced(by: pitch * y)
                let value = values[(y * 4 + x) % values.count]
                if type == kCVPixelFormatType_DisparityFloat16 || type == kCVPixelFormatType_DepthFloat16 {
                    row.storeBytes(of: Float16(value).bitPattern, toByteOffset: 2 * x, as: UInt16.self)
                } else {
                    row.storeBytes(of: value, toByteOffset: 4 * x, as: Float.self)
                }
            }
        }
        return image
    }

    func testAbsentPhotoDoesNotEnableDepthOrInventAnObservation() {
        XCTAssertNil(PhotoDepth.inspect(nil, requestID: 1))
        var state = CameraState()
        state.isRunning = true
        state.photoMetadata.depthSupported = true
        XCTAssertTrue(state.photoDepthSupported)
        XCTAssertFalse(state.photoDepthEnabled)
        state.mode = .video
        XCTAssertFalse(state.photoDepthSupported)
        XCTAssertFalse(state.photoDepthEnabled)
    }

    func testRejectsAspectChangesAndInvalidReferenceSizes() {
        let photo = CGSize(width: 4032, height: 3024)
        XCTAssertTrue(PhotoDepth.sameAspect(CGSize(width: 320, height: 240), photo))
        for map in [CGSize.zero, CGSize(width: 240, height: 320), CGSize(width: 640, height: 360),
                    CGSize(width: 320.1, height: 240), CGSize(width: CGFloat.infinity, height: 240)] {
            XCTAssertFalse(PhotoDepth.sameAspect(map, photo))
        }
    }

    func testPositiveCoverageCountsHolesWithoutReturningDistances() throws {
        for type in [kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DepthFloat32,
                     kCVPixelFormatType_DisparityFloat16, kCVPixelFormatType_DisparityFloat32] {
            let image = try buffer(type, [0, 1, -1, .nan, 1.25, .infinity, 2, 3])
            XCTAssertEqual(PhotoDepth.sample(image, type: type), .init(positiveSamples: 4, totalSamples: 8))
        }
    }

    func testNoSignalFromMismatchedTypesColorBuffersOrEntirelyInvalidMaps() throws {
        let map = try buffer(kCVPixelFormatType_DepthFloat32, [.nan, .infinity, 0, -1])
        XCTAssertNil(PhotoDepth.sample(map, type: kCVPixelFormatType_DepthFloat32))
        let finite = try buffer(kCVPixelFormatType_DepthFloat32, [1])
        XCTAssertNil(PhotoDepth.sample(finite, type: kCVPixelFormatType_DisparityFloat32))
        let color = try buffer(kCVPixelFormatType_32BGRA, [1])
        XCTAssertNil(PhotoDepth.sample(color, type: kCVPixelFormatType_32BGRA))
    }
}
