import CoreGraphics
import XCTest
@testable import ViewFinder

@MainActor
final class ShotReviewTests: XCTestCase {
    private func thumbnail(gray: CGFloat) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
                                           bytesPerRow: 256, space: CGColorSpaceCreateDeviceGray(),
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        return try XCTUnwrap(context.makeImage())
    }

    func testOrdinaryPhotoReplacesBrightWarningWithoutNewMessage() async throws {
        let review = ShotReview()
        review.add(1, image: try thumbnail(gray: 1))
        await review.pending?.value
        XCTAssertTrue(review.message?.contains("高光") == true)
        let normal = try thumbnail(gray: 0.5)
        review.add(2, image: normal)
        XCTAssertNil(review.message)
        await review.pending?.value
        XCTAssertNil(review.message)
        XCTAssertTrue(review.latest === normal)
    }

    func testDuplicateAndOutOfOrderCallbacksCannotReplaceNewestThumbnail() async throws {
        let review = ShotReview()
        let newest = try thumbnail(gray: 0)
        let other = try thumbnail(gray: 1)
        review.add(20, image: newest)
        for id in (1...20).reversed() { review.add(Int64(id), image: other) }
        await review.pending?.value
        XCTAssertTrue(review.latest === newest)
        XCTAssertTrue(review.message?.contains("暗部") == true)
    }

    func testClearCancelsAndPreventsOldResultFromReturning() async throws {
        let review = ShotReview()
        let bright = try thumbnail(gray: 1)
        review.add(9, image: bright)
        let old = review.pending
        review.clear()
        await old?.value
        review.add(9, image: bright)
        XCTAssertNil(review.pending)
        XCTAssertNil(review.message)
        XCTAssertNil(review.latest)
        review.add(10, image: bright)
        await review.pending?.value
        XCTAssertTrue(review.latest === bright)
    }
}
