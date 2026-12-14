#if DEBUG
import simd

/// C04 layout for synthetic playback only. Tests supply a known Metal clip matrix.
/// No inferred camera intrinsics or live world transforms feed this projection.
struct ReplayProjection {
    typealias XY = SIMD2<Double>

    struct Gate {
        let number: Int
        let corners: [XY]
        let isCurrent: Bool
    }

    let gates: [Gate]
    let edge: XY?
    let floorPath: [XY?]
    let chevron: [XY]
    let beat: XY?

    init?(replay: GateReplay, clipFromWorld: simd_double4x4, elapsed: Double, duration: Double) {
        guard replay.hasPose, elapsed.isFinite, duration.isFinite, duration > 0 else { return nil }
        let route = replay.route
        let right = SpatialRoute.Point(-route.forward.z, 0, route.forward.x)
        let down = SpatialRoute.Point(0, -GateReplay.halfHeight, 0)
        let half = right * GateReplay.halfWidth
        func project(_ point: SpatialRoute.Point) -> XY? {
            let clip = clipFromWorld * SIMD4(point, 1)
            guard clip.w.isFinite, clip.w > 0, clip.z >= 0, clip.z <= clip.w else { return nil }
            let result = XY(clip.x, -clip.y) / (2 * clip.w) + 0.5
            return result.x.isFinite && result.y.isFinite ? result : nil
        }

        let current = replay.count + 1
        var visible: [Gate] = []
        var marker: XY?
        // Paint the current gate last. A gate behind the camera has no unambiguous edge cue.
        for number in stride(from: 3, through: current, by: -1) {
            let center = route.center(of: number)
            guard let xy = project(center) else { continue }
            let offset = xy - 0.5
            let extent = max(abs(offset.x), abs(offset.y))
            if extent > 0.5 {
                if number == current { marker = 0.5 + offset * (0.5 / extent) }
                continue
            }
            let points = [center - half - down, center + half - down,
                          center + half + down, center - half + down].compactMap(project)
            if points.count == 4 {
                visible.append(Gate(number: number, corners: points, isCurrent: number == current))
            }
        }
        gates = visible
        edge = marker
        func floorPoint(_ progress: Double) -> SpatialRoute.Point {
            route.origin + down + route.forward * (route.length * progress)
        }
        floorPath = (0...32).map { project(floorPoint(Double($0) / 32)) }
        let tip = floorPoint(Double(current) / 4)
        let base = tip - route.forward * 0.15
        let arrow = [base - right * 0.10, tip, base + right * 0.10].compactMap(project)
        chevron = arrow.count == 3 ? arrow : []
        beat = project(floorPoint(min(1, max(0, elapsed / duration))))
    }
}
#endif
