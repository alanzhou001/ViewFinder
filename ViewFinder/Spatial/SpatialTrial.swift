#if DEBUG
import Foundation
import simd

/// R07 replay coordinates are in metres. No output of this experiment drives the live HUD.
struct SpatialRoute {
    typealias Point = SIMD3<Double>
    let world: UUID
    let origin: Point
    let forward: Point
    let length: Double

    init?(world: UUID, origin: Point, end: Point) {
        let flat = Point(end.x - origin.x, 0, end.z - origin.z)
        let scale = simd_length(flat)
        guard scale.isFinite, scale > 0, origin.y.isFinite, end.y.isFinite else { return nil }
        self.world = world
        self.origin = origin
        forward = flat / scale
        length = scale
    }

    func center(of gate: Int) -> Point {
        origin + forward * (length * Double(gate) / 4)
    }

    func local(_ point: Point) -> Point {
        let delta = point - origin
        return Point(simd_dot(delta, forward),
                     simd_dot(delta, Point(-forward.z, 0, forward.x)), delta.y)
    }
}

/// The dimensions and continuity limits are test fixtures, not a device calibration.
struct GateReplay {
    static let halfWidth = 0.30
    static let halfHeight = 0.50
    let route: SpatialRoute
    private(set) var count = 0
    private(set) var canShowSubject = false
    private(set) var hasPose = false
    private(set) var needsReview = false
    private var last: (time: Double, point: SpatialRoute.Point)?
    private var contactFromBehind = false

    init(route: SpatialRoute) {
        self.route = route
    }

    /// Resume only after independently verifying the anchors in the original world.
    mutating func confirmAlignment(world: UUID) {
        guard needsReview, world == route.world else { return }
        needsReview = false
        last = nil
        contactFromBehind = false
    }

    private mutating func losePose() {
        needsReview = true
        hasPose = false
        last = nil
        contactFromBehind = false
    }

    mutating func updateSubject(visible: Bool) {
        canShowSubject = visible
    }

    mutating func observe(_ point: SpatialRoute.Point?, time: Double, world: UUID,
                          subjectVisible: Bool = true, discontinuity: Bool = false) {
        updateSubject(visible: subjectVisible)
        guard !needsReview, let point, time.isFinite, route.world == world, !discontinuity,
              point.x.isFinite, point.y.isFinite, point.z.isFinite else {
            return losePose()
        }
        let here = route.local(point)
        hasPose = true
        defer { if hasPose { last = (time, here) } }
        guard let last else { return }
        guard time > last.time, time - last.time <= 0.20,
              simd_distance(last.point, here) < route.length / 4 else {
            return losePose()
        }
        guard count < 3 else { return }
        let plane = route.length * Double(count + 1) / 4
        let from = last.point.x - plane, to = here.x - plane
        // Avoid treating floating-point roundoff on the rotated test plane as a crossing.
        let epsilon = 1e-9
        func inside(_ p: SpatialRoute.Point) -> Bool {
            abs(p.y) <= Self.halfWidth && abs(p.z) <= Self.halfHeight
        }
        if abs(to) <= epsilon {
            contactFromBehind = (from < -epsilon || contactFromBehind) && inside(here)
            return
        }
        defer { contactFromBehind = false }
        guard to > epsilon else { return }
        if from < -epsilon {
            let t = -from / (to - from)
            if inside(last.point + (here - last.point) * t) { count += 1 }
        } else if abs(from) <= epsilon, contactFromBehind {
            count += 1
        }
    }
}

/// Endpoint error for manually marked, level 4 m trials. The camera must be held above
/// each physical mark. No inferred paths are bridged across a tracking gap.
struct ScaleTrials {
    private(set) var errors: [Double] = []
    private(set) var invalid = 0
    private var origin: SIMD3<Double>?
    private var latest: (time: Double, point: SIMD3<Double>)?
    private(set) var floorSeen = false
    var measuring: Bool { origin != nil }

    mutating func invalidate() {
        if measuring { invalid += 1 }
        latest = nil
        origin = nil
        floorSeen = false
    }

    mutating func observe(point: SIMD3<Double>, time: Double, horizontalPlane: Bool) {
        guard horizontalPlane, time.isFinite, point.x.isFinite, point.y.isFinite, point.z.isFinite else {
            invalidate()
            return
        }
        if let latest, time <= latest.time || time - latest.time > 0.2 ||
            simd_distance(point, latest.point) > 0.75 {
            invalidate()
        }
        latest = (time, point)
        floorSeen = true
    }

    func ready(at time: Double) -> Bool {
        guard let latest else { return false }
        return floorSeen && (0...0.2).contains(time - latest.time)
    }

    mutating func mark(at time: Double) {
        guard ready(at: time), let position = latest?.point else {
            invalidate()
            return
        }
        if let origin {
            errors.append(hypot(position.x - origin.x, position.z - origin.z) - 4)
            self.origin = nil
        } else {
            origin = position
        }
    }
}
#endif
