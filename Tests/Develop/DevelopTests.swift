import CoreImage
import XCTest
@testable import ViewFinder

final class DevelopTests: XCTestCase {
    func testRenderNewFullSizeCopyKeepsOriginal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("before.jpg")
        let target = dir.appendingPathComponent("copy.jpg")
        let source = CIImage(color: CIColor(red: 0.25, green: 0.35, blue: 0.55))
            .cropped(to: CGRect(x: 0, y: 0, width: 1700, height: 80))
        try CIContext().writeJPEGRepresentation(of: source, to: url, colorSpace: CGColorSpaceCreateDeviceRGB())
        let data = try Data(contentsOf: url)
        let renderer = DevelopRenderer()
        let frame = try await renderer.loadDocument(url)
        XCTAssertLessThanOrEqual(frame.before.width, 1536)
        try await renderer.renderCopy(frame, settings: .init(exposure: 0.5), format: .jpeg, to: target)
        let image = try XCTUnwrap(CIImage(contentsOf: target))
        XCTAssertEqual(image.extent.size, source.extent.size)
        do {
            try await renderer.renderCopy(frame, settings: .init(), format: .jpeg, to: url)
            XCTFail("Must not overwrite input")
        } catch DevelopFailure.render {}
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertNotEqual(try Data(contentsOf: target), data)
    }
}
