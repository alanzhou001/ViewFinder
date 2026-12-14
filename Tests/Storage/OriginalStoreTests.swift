import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ViewFinder

private final class TestLibrary: OriginalLibrary {
    var allowsAdding = false
    var rejects = false
    var imports = [[OriginalResource]]()
    var onImport: (() async throws -> Void)?

    func add(_ resources: [OriginalResource]) async throws {
        imports.append(resources)
        try await onImport?()
        if rejects { throw CameraError("测试拒绝") }
    }
}

final class OriginalStoreTests: XCTestCase {
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let library = TestLibrary()

    private func makeStore() -> OriginalStore {
        OriginalStore(folder: root.appendingPathComponent("Originals"),
                      manifests: root.appendingPathComponent("Receipts"), library: library)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    private func jpeg(width: Int = 32) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 20, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.6, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 20))
        let data = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        return data as Data
    }

    func testUnavailableStagingAbortsBeforeCameraOrLibraryWork() throws {
        let store = makeStore()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let existing = Data("not-a-directory".utf8)
        try existing.write(to: store.folder)
        XCTAssertThrowsError(try store.prepare(format: .jpeg))
        XCTAssertEqual(try Data(contentsOf: store.folder), existing)
        XCTAssertTrue(library.imports.isEmpty)
    }

    func testDeniedThenRejectedThenSavedOnce() async throws {
        let store = makeStore()
        let ticket = try store.prepare(format: .jpeg)
        let file = ticket.file(.jpg, in: store.folder)
        let original = try jpeg()
        try original.write(to: file)
        let retained = try await store.finish(ticket)
        XCTAssertEqual(retained.status, .recoverable)
        XCTAssertTrue(retained.canRetry)
        XCTAssertTrue(library.imports.isEmpty)
        library.allowsAdding = true
        library.rejects = true
        let failedImport = try await store.retry(ticket.id)
        XCTAssertTrue(failedImport.canRetry)
        XCTAssertEqual(try Data(contentsOf: file), original)
        library.rejects = false
        let saved = try await store.retry(ticket.id)
        XCTAssertEqual(saved.status, .saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(library.imports.last?.first?.type, .photo)
        _ = try await makeStore().retry(ticket.id)
        XCTAssertEqual(library.imports.count, 2)
    }

    func testUncertainReceiptOnRelaunchCannotResubmit() async throws {
        let store = makeStore()
        let ticket = try store.prepare(format: .jpeg)
        try jpeg().write(to: ticket.file(.jpg, in: store.folder))
        library.allowsAdding = true
        let relaunched = makeStore()
        library.onImport = {
            let pending = try await relaunched.retry(ticket.id)
            XCTAssertTrue(pending.receiptUncertain)
            XCTAssertFalse(pending.canRetry)
            XCTAssertEqual(pending.files.count, 1)
        }
        _ = try await store.finish(ticket)
        library.onImport = nil
        XCTAssertEqual(library.imports.count, 1)
    }

    func testRelaunchRecoversStagingWithoutAutomaticImport() async throws {
        let store = makeStore()
        let ticket = try store.prepare(format: .jpeg)
        try jpeg().write(to: ticket.file(.jpg, in: store.folder))
        library.allowsAdding = true
        let active = try await store.history()
        XCTAssertTrue(active.isEmpty)
        let history = try await makeStore().history()
        XCTAssertEqual(history.first?.status, .recoverable)
        XCTAssertEqual(history.first?.canRetry, true)
        XCTAssertTrue(library.imports.isEmpty)
    }

    func testMissingRAWAndDamagedMovieNeverReportSaved() async throws {
        let store = makeStore()
        library.allowsAdding = true
        let dual = try store.prepare(format: .rawJPEG)
        let processed = dual.file(.jpg, in: store.folder)
        try jpeg().write(to: processed)
        let partial = try await store.finish(dual)
        XCTAssertEqual(partial.status, .partial)
        XCTAssertEqual(partial.files, [processed])
        XCTAssertFalse(partial.canRetry)
        let movie = try store.prepare(format: nil)
        let url = movie.file(.mov, in: store.folder)
        try Data("invalid".utf8).write(to: url)
        let failure = try await store.finish(movie, interrupted: true)
        XCTAssertEqual(failure.status, .failed)
        XCTAssertTrue(failure.files.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(library.imports.isEmpty)
    }

    func testReplacementDuringImportIsNeverDeleted() async throws {
        let store = makeStore()
        let ticket = try store.prepare(format: .jpeg)
        let file = ticket.file(.jpg, in: store.folder)
        let original = try jpeg()
        try original.write(to: file)
        let replacement = try jpeg(width: 100)
        library.allowsAdding = true
        library.onImport = { [weak library] in
            try replacement.write(to: file, options: .atomic)
            let importedURL = try XCTUnwrap(library?.imports.first?.first?.url)
            XCTAssertNotEqual(importedURL.deletingLastPathComponent(), store.folder)
            XCTAssertEqual(try Data(contentsOf: importedURL), original)
        }
        let saved = try await store.finish(ticket)
        library.onImport = nil
        XCTAssertEqual(saved.status, .saved)
        XCTAssertEqual(try Data(contentsOf: file), replacement)
        XCTAssertFalse(saved.canRetry)
        let importedURL = try XCTUnwrap(library.imports.first?.first?.url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: importedURL.path))
    }

    func testSnapshotOutOfSpacePreservesExportAndAllowsManualRetry() async throws {
        let store = OriginalStore(folder: root.appendingPathComponent("Originals"),
                                  manifests: root.appendingPathComponent("Receipts"), library: library,
                                  copyForImport: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        library.allowsAdding = true
        let ticket = try store.prepare(format: .jpeg)
        let file = ticket.file(.jpg, in: store.folder)
        let original = try jpeg()
        try original.write(to: file)
        let pending = try await store.finish(ticket)
        XCTAssertTrue(library.imports.isEmpty)
        XCTAssertTrue(pending.message.contains("空间"))
        XCTAssertTrue(pending.canRetry)
        XCTAssertFalse(pending.receiptUncertain)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(pending.files.first)), original)
        let saved = try await makeStore().retry(ticket.id)
        XCTAssertEqual(saved.status, .saved)
        XCTAssertEqual(library.imports.count, 1)
    }

    func testRejectedImportKeepsPrivateOriginalIfPublicCopyWasReplaced() async throws {
        let store = makeStore()
        let ticket = try store.prepare(format: .jpeg)
        let file = ticket.file(.jpg, in: store.folder)
        let original = try jpeg()
        try original.write(to: file)
        let replacement = try jpeg(width: 60)
        library.allowsAdding = true
        library.rejects = true
        library.onImport = { try replacement.write(to: file, options: .atomic) }
        let pending = try await store.finish(ticket)
        XCTAssertEqual(pending.status, .recoverable)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(pending.files.first)), original)
        library.onImport = nil
        library.rejects = false
        let saved = try await makeStore().retry(ticket.id)
        XCTAssertEqual(saved.status, .saved)
        XCTAssertEqual(try Data(contentsOf: file), replacement)
    }

    func testFrameRateColorAndOrientationMustMatchTheRequest() {
        for nominal in [24, 30] {
            for fractional in [false, true] {
                let profile = MovieProfile(width: 64, height: 64, fps: nominal, color: .standard,
                                           fractional: fractional)
                let expected = VideoExpectation(profile, codec: nil)
                XCTAssertTrue(expected.matchesFrameRate(Double(Float(profile.frameRate))))
                XCTAssertEqual(expected.matchesFrameRate(Double(nominal)), !fractional)
                XCTAssertEqual(expected.matchesFrameRate(Double(nominal) * 1000 / 1001), fractional)
                let primaries = kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String
                let transfer = kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String
                XCTAssertFalse(expected.matchesColor(transfer: nil, primaries: nil, log: nil))
                XCTAssertFalse(expected.matchesColor(transfer: nil, primaries: primaries, log: nil))
                XCTAssertFalse(expected.matchesColor(transfer: transfer, primaries: nil, log: nil))
                XCTAssertTrue(expected.matchesColor(transfer: transfer, primaries: primaries, log: nil))
            }
        }
        XCTAssertTrue(OriginalInspection.matchesRotation(.init(rotationAngle: -.pi / 2), expectedDegrees: 270))
        XCTAssertFalse(OriginalInspection.matchesRotation(.init(rotationAngle: -.pi / 2), expectedDegrees: 90))
        XCTAssertFalse(OriginalInspection.matchesRotation(.init(scaleX: 1, y: -1), expectedDegrees: 0))
    }

    func testRotatedAndFractionalMismatchKeepsMOVAndSkipsLibrary() async throws {
        let store = makeStore()
        library.allowsAdding = true
        let profile = MovieProfile(width: 64, height: 64, fps: 30, color: .standard, fractional: true)
        let expected = VideoExpectation(profile, codec: MovieCodec(type: .h264))
        let ticket = try store.prepare(format: nil, requiresAudio: false, profile: expected, expectedRotationDegrees: 90)
        let file = ticket.file(.mov, in: store.folder)
        try await SyntheticMovie.write(to: file, audio: false)
        let result = try await store.finish(ticket)
        XCTAssertEqual(result.status, .partial)
        XCTAssertTrue(result.message.contains("方向"))
        XCTAssertTrue(result.message.contains("帧率"))
        XCTAssertEqual(result.files, [file])
        XCTAssertTrue(library.imports.isEmpty)
    }

    func testCorruptedOrMovedFileDoesNotReachLibraryOnRetry() async throws {
        let store = makeStore()
        let ticket = try store.prepare(format: .jpeg)
        let file = ticket.file(.jpg, in: store.folder)
        try jpeg().write(to: file)
        _ = try await store.finish(ticket)
        try Data([0, 1, 2]).write(to: file)
        library.allowsAdding = true
        let failed = try await store.retry(ticket.id)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertTrue(library.imports.isEmpty)
    }

    func testTwentyShuttersInReverseOrderIgnoreStaleAndDuplicateCallbacks() async throws {
        let store = makeStore()
        let finished = expectation(description: "Exactly one receipt per shutter")
        let thumbs = expectation(description: "Thumbnails belong to their own requests")
        finished.expectedFulfillmentCount = 20
        thumbs.expectedFulfillmentCount = 20
        var writers = [CaptureWriter]()
        for id in 1...20 {
            let writer = try CaptureWriter(format: .jpeg, requestID: Int64(id), store: store, started: {}) { result in
                if case .failure(let error) = result { XCTFail(error.localizedDescription) }
                finished.fulfill()
            }
            writer.onThumbnail = { requestID, image in
                XCTAssertEqual(requestID, Int64(id))
                XCTAssertEqual(image.width, 32 + id)
                thumbs.fulfill()
            }
            writers.append(writer)
        }
        for (index, writer) in writers.enumerated().reversed() {
            let id = Int64(index + 1)
            let data = try jpeg(width: 33 + index)
            writer.receive(.jpg, requestID: id + 20) { Data() }
            writer.complete(requestID: id + 20)
            writer.receive(.jpg, requestID: id) { data }
            writer.receive(.jpg, requestID: id) { Data() }
            writer.complete(requestID: id)
            writer.complete(requestID: id)
        }
        await fulfillment(of: [finished, thumbs], timeout: 15)
        let records = try await store.history()
        XCTAssertEqual(Set(records.map(\.id)).count, 20)
        XCTAssertEqual(Set(records.flatMap(\.files)).count, 20)
        XCTAssertTrue(records.allSatisfy { $0.status == .recoverable })
    }

    func testMOVReadbackRejectsMissingAudioAndPreservesInterruptedClips() async throws {
        let store = makeStore()
        let sound = try store.prepare(format: nil)
        let url = sound.file(.mov, in: store.folder)
        try await SyntheticMovie.write(to: url, audio: true)
        let valid = try await store.finish(sound)
        XCTAssertEqual(valid.status, .recoverable)
        XCTAssertTrue(valid.readback.first?.contains("有音轨") == true)
        let wrongSpec = VideoExpectation(MovieProfile(width: 1920, height: 1080, fps: 60, color: .hdr),
                                         codec: MovieCodec(type: .hevc))
        let mismatch = try store.prepare(format: nil, profile: wrongSpec)
        try FileManager.default.copyItem(at: url, to: mismatch.file(.mov, in: store.folder))
        let rejected = try await store.finish(mismatch)
        XCTAssertEqual(rejected.status, .partial)
        for label in ["尺寸", "帧率", "编码", "色彩"] { XCTAssertTrue(rejected.message.contains(label)) }
        let interrupted = try store.prepare(format: nil)
        try FileManager.default.copyItem(at: url, to: interrupted.file(.mov, in: store.folder))
        let clip = try await store.finish(interrupted, interrupted: true)
        XCTAssertEqual(clip.status, .partial)
        XCTAssertFalse(clip.files.isEmpty)
        let silent = try store.prepare(format: nil)
        try await SyntheticMovie.write(to: silent.file(.mov, in: store.folder), audio: false)
        let missing = try await store.finish(silent)
        XCTAssertEqual(missing.status, .partial)
        XCTAssertTrue(missing.message.contains("音轨"))
        XCTAssertFalse(missing.canRetry)
        XCTAssertTrue(library.imports.isEmpty)
    }
}
