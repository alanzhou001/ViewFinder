import simd
import XCTest
@testable import ViewFinder

final class PhotoPositionTests: XCTestCase {
    private typealias Geometry = PhotoPositionGeometry
    private let size = CGSize(width: 1920, height: 1440)
    private let intrinsics = simd_float3x3(columns: (
        .init(1200, 0, 0), .init(0, 1200, 0), .init(959.5, 719.5, 1)
    ))

    private func model(_ pose: simd_float4x4 = matrix_identity_float4x4,
                       display: CGAffineTransform = .identity) throws -> Geometry {
        try XCTUnwrap(Geometry(k: intrinsics, pose: pose, image: size, display: display))
    }

    func testHighConfidenceCenterAndConsistentNeighborhoodRequired() {
        var samples = [Float?](repeating: 1.1, count: 9)
        samples[3] = nil
        samples[5] = nil
        XCTAssertEqual(Geometry.neighborhood(samples), 1.1)
        samples[0] = 2
        XCTAssertNil(Geometry.neighborhood(samples))
        samples[0] = nil
        XCTAssertNil(Geometry.neighborhood(samples))
        samples = [Float?](repeating: 2, count: 9)
        samples[4] = nil
        XCTAssertNil(Geometry.neighborhood(samples))
        samples[4] = .infinity
        XCTAssertNil(Geometry.neighborhood(samples))
        XCTAssertNil(Geometry.neighborhood([]))
    }

    func testDepthIsAxialAndShiftIsOppositeToDesiredImageMotion() throws {
        let geometry = try model()
        let world = try XCTUnwrap(geometry.world(.init(x: 0.75, y: 0.25), depth: 2))
        XCTAssertEqual(world.x, 0.8, accuracy: 1e-5)
        XCTAssertEqual(world.y, 0.6, accuracy: 1e-5)
        XCTAssertEqual(world.z, -2, accuracy: 1e-5)
        XCTAssertEqual(geometry.shift(for: world, targetX: 0.5), .right)
        XCTAssertEqual(geometry.shift(for: world, targetX: 0.8), .left)
        var camera = matrix_identity_float4x4
        camera[3].x = 0.8
        let moved = try model(camera)
        XCTAssertEqual(moved.shift(for: world, targetX: 0.5), .centered)
        XCTAssertEqual(try XCTUnwrap(moved.project(world)).location.y, 0.25, accuracy: 1e-5)
    }

    func testPortraitSensorTurnAndAspectFillUseOneTransform() throws {
        let portrait = CGAffineTransform(a: 0, b: 1.4, c: -1, d: 0, tx: 1, ty: -0.2)
        let rotation = simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 0, 1))
        let geometry = try model(simd_float4x4(rotation), display: portrait)
        let p = CGPoint(x: 0.6, y: 0.75)
        let sensor = try XCTUnwrap(geometry.sensor(p))
        XCTAssertEqual(sensor.x, 0.95 / 1.4, accuracy: 0.00001)
        XCTAssertEqual(sensor.y, 0.4, accuracy: 0.00001)
        let world = try XCTUnwrap(geometry.world(p, depth: 1.5))
        let location = try XCTUnwrap(geometry.project(world)).location
        XCTAssertEqual(location.x, p.x, accuracy: 0.00001)
        XCTAssertEqual(location.y, p.y, accuracy: 0.00001)
        XCTAssertEqual(geometry.shift(for: world, targetX: 1.0/3), .right)
        let tilted = try model(display: portrait)
        XCTAssertNil(tilted.shift(for: .init(0,0,-2), targetX: 1.0/3))
    }

    func testRejectMirroredBehindCameraOffscreenAndInvalidTransforms() throws {
        let invalid = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1, ty: 0)
        XCTAssertNil(Geometry(k: intrinsics, pose: matrix_identity_float4x4, image: size, display: invalid))
        var scaled = matrix_identity_float4x4
        scaled[2].z = 2
        XCTAssertNil(Geometry(k: intrinsics, pose: scaled, image: size, display: .identity))
        let geometry = try model()
        XCTAssertNil(geometry.world(.init(x: -0.01, y: 0.1), depth: 2))
        XCTAssertNil(geometry.world(.zero, depth: .nan))
        XCTAssertNil(geometry.project(.init(0, 0, 2)))
        XCTAssertNil(geometry.project(.init(3, 0, -1)))
        XCTAssertNil(geometry.shift(for: .init(0, 0, -1), targetX: 1.1))
    }

    func testDepthOcclusionAndProjectionDisagreementRevokeHint() {
        let p = CGPoint(x: 0.33, y: 0.4)
        XCTAssertTrue(Geometry.consistent(projected: p, rendered: p, expectedDepth: 2, observedDepth: 2.02))
        XCTAssertFalse(Geometry.consistent(projected: p, rendered: p, expectedDepth: 2, observedDepth: 1))
        XCTAssertFalse(Geometry.consistent(projected: p, rendered: .init(x: 0.37, y: 0.4),
                                           expectedDepth: 2, observedDepth: 2))
    }

    func testStabilityRequiresFreshContinuousEvidence() {
        var gate = PhotoPositionStability()
        XCTAssertNil(gate.check(.right, at: 0, now: 0.03))
        XCTAssertNil(gate.check(.right, at: 0.05, now: 0.08))
        XCTAssertEqual(gate.check(.right, at: 0.11, now: 0.12), .right)
        XCTAssertNil(gate.check(.left, at: 0.16, now: 0.2))
        XCTAssertNil(gate.check(nil, at: 0.2, now: 0.2))
        for stamp in [1.0, 1.13, 1.25, 1.37] {
            XCTAssertNil(gate.check(.centered, at: stamp, now: stamp))
        }
        XCTAssertEqual(gate.check(.centered, at: 1.42, now: 1.5), .centered)
        XCTAssertNil(gate.check(.centered, at: 1.43, now: 1.65))
        XCTAssertFalse(Geometry.fresh(2, now: 1.99))
        XCTAssertFalse(Geometry.fresh(.nan, now: 2))
    }
}
