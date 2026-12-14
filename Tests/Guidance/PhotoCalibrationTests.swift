import XCTest
import SwiftUI
@testable import ViewFinder

final class PhotoCalibrationTests: XCTestCase {
    private let size = CGSize(width: 1200, height: 900)
    private var model: PhotoRayModel {
        PhotoRayModel(dimensions: size, fx: 1000, fy: 900, cx: 540, cy: 420)!
    }

    func testHorizontalAndCroppedRayUseTheSameOffAxisProjection() throws {
        let p = CGPoint(x: 0.70, y: 0.60)
        let q = CGPoint(x: 8.0 / 15.0, y: 0.60)
        let cropped = try XCTUnwrap(PhotoRayModel(dimensions: .init(width: 1600, height: 900),
            fx: 1000, fy: 900, cx: 740, cy: 420, visible: CGRect(x: 0.125, y: 0, width: 0.75, height: 1)))
        for camera in [model, cropped] {
            let turn = try XCTUnwrap(camera.proposal(from: p, to: q, reserve: 0.01))
            XCTAssertEqual(turn.direction, "右转")
            XCTAssertEqual(turn.degrees, 10.988651, accuracy: 0.0001)
            let projected = try XCTUnwrap(camera.project(p, by: turn))
            XCTAssertEqual(projected.x, q.x, accuracy: 0.00001)
            XCTAssertEqual((projected.y - q.y) * 900, -4.48758, accuracy: 0.001)
        }
        XCTAssertFalse(model.matches(cropped))
    }

    func testPitchDirectionAndUnsafeResidual() throws {
        let p = CGPoint(x: 0.6, y: 0.3)
        let q = CGPoint(x: 0.6, y: 0.5)
        let turn = try XCTUnwrap(model.proposal(from: p, to: q, reserve: 0.01))
        XCTAssertEqual(turn.direction, "上仰")
        XCTAssertEqual(turn.degrees, -11.371475, accuracy: 0.0001)
        let projected = try XCTUnwrap(model.project(p, by: turn))
        XCTAssertEqual((projected.x - q.x) * 1200, -2.350482, accuracy: 0.001)
        let wide = try XCTUnwrap(PhotoRayModel(dimensions: size, fx: 1000, fy: 1000, cx: 600, cy: 450))
        let a = CGPoint(x: 0.5, y: 0.5245), b = CGPoint(x: 0.975, y: 0.4755)
        let excessive = try XCTUnwrap(wide.solve(a, to: b, horizontal: true))
        XCTAssertEqual(excessive.degrees, -29.683140, accuracy: 0.001)
        XCTAssertNil(wide.proposal(from: a, to: b, reserve: 0))
        XCTAssertNil(wide.proposal(from: a, to: a, reserve: 0))
        XCTAssertNil(PhotoRayModel(dimensions: size, fx: 1000, fy: 1000, cx: 600, cy: 450, mirrored: true))
        XCTAssertNil(model.solve(.init(x: -0.1, y: 0.2), to: q, horizontal: true))
    }

    func testGyroSignsAndMissingOrContaminatedSamples() throws {
        func motion(_ rotation: Double, _ x: Double, _ y: Double, roll: Double = 0, accel: Double = 0) -> [PhotoMotion] {
            (0...10).map {
                .sample(time: Double($0) * 0.01, x: x, y: y, z: roll, acceleration: accel, rotation: rotation)
            }
        }
        func integrated(_ samples: [PhotoMotion]) -> PhotoTurn? { PhotoMotion.between(samples, from: 0, to: 0.1) }
        for samples in [motion(90, 0, -0.5), motion(0, -0.5, 0), motion(180, 0.5, 0)] {
            let turn = try XCTUnwrap(integrated(samples))
            XCTAssertEqual(turn.direction, "右转")
            XCTAssertEqual(turn.degrees, 2.86479, accuracy: 0.0001)
        }
        XCTAssertEqual(integrated(motion(90, -0.5, 0))?.direction, "下俯")
        XCTAssertNil(integrated(motion(90, -0.5, 0.3)))
        XCTAssertNil(integrated(motion(90, 0.5, 0, roll: 0.1)))
        XCTAssertNil(integrated(motion(90, 0.5, 0, accel: 0.2)))
        XCTAssertNil(integrated(Array(motion(90, 0.5, 0).dropLast())))
    }

    private func chart(shift: Int, period: Int = 192) throws -> PhotoRegistration {
        var bytes = [UInt8]()
        for y in 0..<144 {
            for x in 0..<192 {
                let u = (x + 192 - shift) % period
                var bits = UInt32(u + (y % period) * 193 + 13) &* 2_654_435_761
                bits = (bits ^ (bits >> 16)) &* 2_246_822_519
                bytes.append(UInt8(truncatingIfNeeded: bits >> 18))
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: 192, height: 144, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: 192, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try XCTUnwrap(PhotoRegistration(image: image, width: 192, height: 144))
    }

    func testNaturalRegistrationRejectsAmbiguousAndDisplacedFeatures() throws {
        let reference = try chart(shift: 0)
        let pairs = reference.matches(in: try chart(shift: 1))
        XCTAssertTrue(RegistrationError(pairs).accepted)
        XCTAssertEqual(RegistrationError(pairs).maxX, 1 / 192.0, accuracy: 0.0001)
        XCTAssertFalse(RegistrationError(reference.matches(in: try chart(shift: 4))).accepted)
        XCTAssertFalse(RegistrationError(pairs.filter { $0.source.x > 0.5 }).accepted)
        for period in [1, 5] {
            let repeated = try chart(shift: 0, period: period)
            XCTAssertTrue(repeated.matches(in: repeated).isEmpty)
        }
    }

    func testDirectionRequiresTwoFreshShotsAndIndependentMotion() throws {
        let sample = try chart(shift: 0)
        let error = RegistrationError(sample.matches(in: sample))
        var result = PhotoVerification()
        let right = PhotoTurn(horizontal: true, degrees: 2.4)
        result.record(error, time: 1)
        result.record(error, time: 1.1)
        XCTAssertEqual(result.validShots, 1)
        XCTAssertFalse(result.confirm(right, visual: -2.4))
        XCTAssertFalse(result.confirm(right, visual: 1.4))
        XCTAssertFalse(result.allows(right))
        result.record(error, time: 2)
        XCTAssertFalse(result.allows(right))
        for _ in 0..<5 { XCTAssertTrue(result.confirm(right, visual: 2.45)) }
        XCTAssertTrue(result.allows(right))
        XCTAssertFalse(result.allows(.init(horizontal: true, degrees: -2.4)))
        XCTAssertFalse(result.allows(.init(horizontal: false, degrees: 2.4)))
        XCTAssertFalse(result.allows(.init(horizontal: true, degrees: 4)))
        result.record(.init([]), time: 1.9)
        XCTAssertTrue(result.allows(right))
        result.record(.init([]), time: 3)
        XCTAssertFalse(result.allows(right))
        XCTAssertTrue(result.excursions.isEmpty)
    }

    func testForegroundMotionAloneCannotVerifyCameraTurn() throws {
        let chart = try chart(shift: 0)
        let fixed = chart.matches(in: chart)
        let right = PhotoTurn(horizontal: true, degrees: 2.1)
        let anchor = CGPoint(x: 0.5, y: 0.5)
        XCTAssertFalse(PhotoCalibration.agrees(fixed, gyro: right, model: model, anchor: anchor))
        let pairs = try fixed.map { pair in
            PhotoRegistration.Pair(source: pair.source, observed: try XCTUnwrap(model.project(pair.source, by: right)))
        }
        XCTAssertTrue(PhotoCalibration.agrees(pairs, gyro: right, model: model, anchor: anchor))
        XCTAssertFalse(PhotoCalibration.agrees(pairs.filter { abs($0.source.x - 0.5) > 0.2 },
            gyro: right, model: model, anchor: anchor))
    }

    @MainActor
    func testPhysicalHUDRendersTurnAndStableAlignment() throws {
        for aligned in [true, false] {
            let overlay = PhotoTurnHUD(turn: aligned ? nil : .init(horizontal: true, degrees: 2.4),
                                       aligned: aligned, target: .init(x: 200, y: 150))
                .frame(width: 400, height: 300).background(Color.gray)
            let renderer = ImageRenderer(content: overlay)
            let result = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(result.size.width, 400)
            let attachment = XCTAttachment(image: result)
            attachment.name = aligned ? "verified-alignment" : "verified-turn"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
