import CoreGraphics
import Foundation
import simd

/// ARKit's camera looks down -Z. Image and viewport coordinates run from the top left.
/// Depth is axial distance in camera space, not distance along a normalized ray.
struct PhotoPositionGeometry {
    let k: simd_float3x3
    let pose: simd_float4x4
    let image: CGSize
    let display: CGAffineTransform

    init?(k: simd_float3x3, pose: simd_float4x4, image: CGSize, display: CGAffineTransform) {
        guard FrameIntrinsics.valid(k, size: image),
              [display.a, display.b, display.c, display.d, display.tx, display.ty].allSatisfy(\.isFinite),
              display.a * display.d - display.b * display.c > 0.0001 else { return nil }
        for i in 0..<4 {
            for j in 0..<4 where !pose[i][j].isFinite { return nil }
            guard abs(pose[i].w - (i == 3 ? 1 : 0)) < 0.001 else { return nil }
        }
        guard abs(simd_determinant(pose) - 1) < 0.002 else { return nil }
        for i in 0..<3 {
            for j in 0..<3 where abs(simd_dot(pose[i], pose[j]) - (i == j ? 1 : 0)) > 0.002 { return nil }
        }
        self.k = k
        self.pose = pose
        self.image = image
        self.display = display
    }

    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let workingDepth: ClosedRange<Float> = 0.35...5.0

    func sensor(_ point: CGPoint) -> CGPoint? {
        let p = point.applying(display.inverted())
        guard Self.unit.contains(point), Self.unit.contains(p) else { return nil }
        return p
    }

    func world(_ point: CGPoint, depth: Float) -> SIMD3<Float>? {
        guard let p = sensor(point), Self.workingDepth.contains(depth) else { return nil }
        let x = (Float(p.x * image.width - 0.5) - k[2].x) / k[0].x
        let y = (Float(p.y * image.height - 0.5) - k[2].y) / k[1].y
        let q = pose * SIMD4<Float>(x * depth, -y * depth, -depth, 1)
        guard q.x.isFinite, q.y.isFinite, q.z.isFinite else { return nil }
        return SIMD3(q.x, q.y, q.z)
    }

    func project(_ point: SIMD3<Float>) -> (location: CGPoint, depth: Float)? {
        let local = pose.inverse * SIMD4<Float>(point, 1)
        let z = -local.z
        guard Self.workingDepth.contains(z) else { return nil }
        let x = CGFloat(k[0].x * local.x / z + k[2].x + 0.5) / image.width
        let y = CGFloat(k[2].y - k[1].y * local.y / z + 0.5) / image.height
        let p = CGPoint(x: x, y: y)
        let location = p.applying(display)
        guard Self.unit.contains(p), Self.unit.contains(location) else { return nil }
        return (location, z)
    }

    enum Shift: Equatable { case left, right, centered }

    /// Translation parallel to the current image plane, keeping the phone's attitude fixed.
    /// A position only reference. Never treat a target ray as a walkable path.
    func shift(for point: SIMD3<Float>, targetX: CGFloat) -> Shift? {
        guard let (p, depth) = project(point),
              let target = world(.init(x: targetX, y: p.y), depth: depth),
              let left = world(.init(x: 0.3, y: p.y), depth: depth),
              let right = world(.init(x: 0.7, y: p.y), depth: depth) else { return nil }
        let baseline = right - left
        guard simd_length(baseline) > 0.001, abs(simd_normalize(baseline).y) < 0.12 else { return nil }
        if abs(p.x - targetX) <= 0.025 { return .centered }
        let offset = point - target
        let signed = simd_dot(offset, simd_normalize(baseline))
        guard signed.isFinite, (signed > 0) == (p.x > targetX) else { return nil }
        return signed > 0 ? .right : .left
    }

    /// A 3×3 high-confidence neighborhood must support the tapped pixel itself.
    static func neighborhood(_ samples: [Float?]) -> Float? {
        guard samples.count == 9, let center = samples[4], workingDepth.contains(center) else { return nil }
        let valid = samples.compactMap { $0 }.filter { workingDepth.contains($0) }.sorted()
        guard valid.count >= 7, let lo = valid.first, let hi = valid.last else { return nil }
        let median = valid[valid.count / 2]
        guard hi - lo <= max(0.035, 0.025 * median) else { return nil }
        return median
    }

    static func fresh(_ stamp: TimeInterval, now: TimeInterval) -> Bool {
        stamp.isFinite && stamp >= 0 && now >= stamp && now - stamp <= 0.2
    }

    static func consistent(projected: CGPoint, rendered: CGPoint, expectedDepth: Float,
                           observedDepth: Float) -> Bool {
        unit.contains(projected) && unit.contains(rendered) &&
        hypot(projected.x - rendered.x, projected.y - rendered.y) <= 0.012 &&
        workingDepth.contains(expectedDepth) && workingDepth.contains(observedDepth) &&
        abs(expectedDepth - observedDepth) <= max(0.04, expectedDepth * 0.025)
    }
}

/// Require several independent frames before showing a direction. An invalid sample
/// removes the last direction immediately, including when crossing the target.
struct PhotoPositionStability {
    private var previous: TimeInterval?
    private var first: TimeInterval?
    private var direction: PhotoPositionGeometry.Shift?
    private var count = 0

    mutating func check(_ shift: PhotoPositionGeometry.Shift?, at time: TimeInterval,
                        now: TimeInterval) -> PhotoPositionGeometry.Shift? {
        guard let shift, PhotoPositionGeometry.fresh(time, now: now),
              previous.map({ time > $0 && time - $0 <= 0.2 }) ?? true else {
            self = .init()
            return nil
        }
        if direction != shift { count = 0; first = time; direction = shift }
        previous = time
        count += 1
        guard count >= 3, let first, time - first >= (shift == .centered ? 0.4 : 0.10) else { return nil }
        return shift
    }
}
