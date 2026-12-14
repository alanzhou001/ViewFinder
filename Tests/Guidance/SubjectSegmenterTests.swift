import CoreVideo
import XCTest
@testable import ViewFinder

final class SubjectSegmenterTests: XCTestCase {
    private func mask(_ format: OSType = kCVPixelFormatType_OneComponent8, width: Int = 8, height: Int = 8,
                      pixel: (Int, Int) -> Float) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        let attributes = [kCVPixelBufferBytesPerRowAlignmentKey: 64] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(nil, width, height, format, attributes, &output), kCVReturnSuccess)
        let buffer = try XCTUnwrap(output)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let pitch = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = base.advanced(by: y * pitch)
            for x in 0..<width {
                let value = pixel(x, y)
                switch format {
                case kCVPixelFormatType_OneComponent16Half:
                    row.storeBytes(of: Float16(value), toByteOffset: 2 * x, as: Float16.self)
                case kCVPixelFormatType_OneComponent32Float:
                    row.storeBytes(of: value, toByteOffset: 4 * x, as: Float.self)
                default:
                    row.storeBytes(of: UInt8(value), toByteOffset: x, as: UInt8.self)
                }
            }
        }
        return buffer
    }

    private func point(_ x: Int, _ y: Int) -> CGPoint {
        CGPoint(x: (CGFloat(x) + 0.5) / 8, y: (CGFloat(y) + 0.5) / 8)
    }

    func testSeedChoosesLabelAndIslandRatherThanFirstOrLargestObject() throws {
        let mask = try mask { x, y in
            if (1...2).contains(x) && (1...2).contains(y) { return 7 }
            if x >= 3 && y <= 2 { return 2 }
            if x >= 3 && y >= 3 { return 7 } // Same ID touching only at a corner.
            return 0
        }
        XCTAssertGreaterThan(CVPixelBufferGetBytesPerRow(mask), 8)
        let labels = IndexSet([2, 7])
        let prompts = try XCTUnwrap(SubjectPrompts(seed: point(1, 2)))
        let result = try XCTUnwrap(prompts.selection(from: mask, instances: labels))
        XCTAssertEqual(result.method, .foreground)
        XCTAssertEqual(result.box, CGRect(x: 0.125, y: 0.125, width: 0.25, height: 0.25))
        XCTAssertEqual(result.contour, [
            CGPoint(x: 0.125, y: 0.125), CGPoint(x: 0.375, y: 0.125),
            CGPoint(x: 0.375, y: 0.375), CGPoint(x: 0.125, y: 0.375)
        ])
        XCTAssertNil(prompts.selection(from: mask, instances: IndexSet(integer: 2)))
        XCTAssertNil(SubjectPrompts(seed: point(1, 3))?.selection(from: mask, instances: labels))
        XCTAssertNil(SubjectPrompts(seed: point(1, 2), include: [point(4, 4)])?.selection(from: mask, instances: labels))
        XCTAssertNil(SubjectPrompts(seed: point(1, 2), exclude: [point(2, 1)])?.selection(from: mask, instances: labels))
    }

    func testProbabilityThresholdEdgesAndConcavityPreserveTopLeftOrientation() throws {
        let mask = try mask { x, y in x >= 4 && y >= 4 && (x >= 6 || y >= 6) ? 128 : 127 }
        let seed = CGPoint(x: 1, y: 1)
        let prompts = try XCTUnwrap(SubjectPrompts(seed: seed, include: [point(4, 7)], exclude: [point(4, 4)]))
        let result = try XCTUnwrap(prompts.selection(from: mask))
        XCTAssertEqual(result.method, .iterative)
        XCTAssertEqual(result.box, CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        XCTAssertEqual(result.contour.count, 6)
        XCTAssertTrue(result.contour.contains(CGPoint(x: 0.75, y: 0.75)))
        XCTAssertNil(SubjectPrompts(seed: point(4, 4))?.selection(from: mask))
        XCTAssertNil(SubjectPrompts(seed: seed, include: [point(4, 4)])?.selection(from: mask))
        XCTAssertNil(SubjectPrompts(seed: seed, exclude: [point(5, 7)])?.selection(from: mask))
    }

    func testVisionPromptsFlipOnlyVertically() {
        if #available(iOS 27.0, *) {
            let point = SubjectPrompts.visionPoint(CGPoint(x: 0.75, y: 0.125))
            XCTAssertEqual(point.cgPoint, CGPoint(x: 0.75, y: 0.875))
        }
    }

    func testFloatMasksRejectNonProbabilitiesAndDoNotTreatIDsAsConfidence() throws {
        for format in [kCVPixelFormatType_OneComponent16Half, kCVPixelFormatType_OneComponent32Float] {
            let buffer = try mask(format, width: 16, height: 8) { x, y in
                if y < 2 && x < 3 { return 0.5 }
                return [Float.nan, .infinity, 1.5, 0.49][x % 4]
            }
            let prompts = try XCTUnwrap(SubjectPrompts(seed: .zero))
            let result = try XCTUnwrap(prompts.selection(from: buffer))
            XCTAssertEqual(result.box, CGRect(x: 0, y: 0, width: 0.1875, height: 0.25))
            XCTAssertNil(prompts.selection(from: buffer, instances: IndexSet(integer: 1)))
        }
    }

    func testInvalidPromptsAndDegenerateMasksReturnNothing() throws {
        for invalid in [CGPoint(x: CGFloat.nan, y: 0), CGPoint(x: 0, y: CGFloat.infinity),
                        CGPoint(x: -0.1, y: 0.3), CGPoint(x: 0, y: 1.01)] {
            XCTAssertNil(SubjectPrompts(seed: invalid))
            XCTAssertNil(SubjectPrompts(seed: .zero, include: [invalid]))
            XCTAssertNil(SubjectPrompts(seed: .zero, exclude: [invalid]))
        }
        XCTAssertNil(SubjectPrompts(seed: .zero, exclude: [.zero]))
        let prompts = try XCTUnwrap(SubjectPrompts(seed: .zero))
        XCTAssertNil(prompts.selection(from: try mask { _, _ in 255 }))
        XCTAssertNil(prompts.selection(from: try mask { x, y in x == y ? 255 : 0 }))
        XCTAssertNil(prompts.selection(from: try mask { x, _ in x == 0 ? 255 : 0 }))
        XCTAssertNil(prompts.selection(from: try mask(kCVPixelFormatType_32BGRA) { _, _ in 255 }))
    }

    func testComplexBoundaryStaysBoundedAndBoxUsesAllPixels() throws {
        let buffer = try mask(width: 128, height: 128) { x, y in x <= y && x < 127 ? 255 : 0 }
        let prompts = try XCTUnwrap(SubjectPrompts(seed: .zero))
        let result = try XCTUnwrap(prompts.selection(from: buffer))
        XCTAssertEqual(result.box, CGRect(x: 0, y: 0, width: 127.0 / 128, height: 1))
        XCTAssertTrue((3...128).contains(result.contour.count))
    }

    func testSegmenterDeclinesWrongInputAndCancellationBeforeRunningVision() async throws {
        let invalid = try mask { _, _ in 0 }
        let segmenter = SubjectSegmenter()
        let result = await segmenter.segment(invalid, seed: .zero)
        XCTAssertNil(result)
        let bgra = try mask(kCVPixelFormatType_32BGRA) { _, _ in 0 }
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await segmenter.segment(bgra, seed: .zero)
        }.value
        XCTAssertNil(cancelled)
    }
}
