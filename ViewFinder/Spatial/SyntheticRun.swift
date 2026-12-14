#if DEBUG
import Foundation
import simd

/// Synthetic camera, subject and route. No connection to the capture pipeline.
struct SyntheticFrame {
    enum Path: String, CaseIterable { case straight = "直推", diagonal = "斜移" }
    static let fps = 24
    static let duration = 8
    static let end = duration * fps
    let path: Path
    private(set) var gates: GateReplay
    private(set) var world: UUID
    private(set) var frame = 0
    private(set) var motion = 0
    private(set) var paused = false
    private(set) var selected = false
    private(set) var covered = false
    private(set) var yaw = 0.0

    var elapsed: Double { Double(frame) / Double(Self.fps) }
    var arrived: Bool { motion == Self.end }
    var versionMatches: Bool { world == gates.route.world }
    var position: SpatialRoute.Point {
        gates.route.origin + gates.route.forward * gates.route.length * (Double(motion) / Double(Self.end))
    }

    init(path: Path) {
        self.path = path
        let version = UUID()
        world = version
        let end: SpatialRoute.Point = path == .straight ? [0, 0, 4] : [-sqrt(8), 0, sqrt(8)]
        let route = SpatialRoute(world: version, origin: .zero, end: end)!
        gates = GateReplay(route: route)
        gates.observe(.zero, time: 0, world: version, subjectVisible: false)
    }

    // A synthetic 3:2 pinhole view follows the point being tested. The camera
    // looks to the right as the point moves left, independent of the gate normal.
    private static let focal = 0.62
    private var camera: SpatialRoute.Point { position - [0, 0, 0.8] }
    private var subjectDelta: SpatialRoute.Point { [2.2, 0, 8] - camera }
    var subjectX: Double? {
        guard !covered else { return nil }
        let delta = subjectDelta
        let z = delta.x * sin(yaw) + delta.z * cos(yaw)
        guard z > 0.05 else { return nil }
        let x = 0.5 + Self.focal * (delta.x * cos(yaw) - delta.z * sin(yaw)) / z
        return (0...1).contains(x) ? x : nil
    }

    var projection: ReplayProjection? {
        guard !arrived else { return nil }
        let c = cos(yaw), s = sin(yaw), p = camera
        let depth = SIMD4(s, 0, c, -s * p.x - c * p.z)
        let matrix = simd_double4x4(rows: [
            SIMD4(c, 0, -s, -c * p.x + s * p.z) * (2 * Self.focal),
            SIMD4(0, 3 * Self.focal, 0, 0),
            depth - [0, 0, 0, 0.05], depth
        ])
        return ReplayProjection(replay: gates, clipFromWorld: matrix, elapsed: elapsed, duration: Double(Self.duration))
    }

    private mutating func aim() {
        guard selected, subjectX != nil, gates.hasPose else { return }
        yaw = atan2(subjectDelta.x, subjectDelta.z) - atan((1.0 / 6.0) / Self.focal)
    }

    /// Only new frames can advance gates. Commands on the same frame can revoke
    /// pose or change a 2D lock without manufacturing another position sample.
    mutating func advance() {
        frame += 1
        if !paused && !arrived { motion += 1 }
        gates.observe(gates.needsReview ? nil : position, time: elapsed, world: world,
                      subjectVisible: selected && subjectX != nil)
        aim()
    }

    mutating func apply(_ action: Action) -> String? {
        let label: String
        switch action {
        case .step:
            guard !arrived else { return nil }
            paused.toggle()
            label = paused ? "停步" : "继续移动"
        case .select:
            guard subjectX != nil else { return nil }
            selected.toggle()
            label = selected ? "点选主体" : "取消点选"
        case .cover:
            covered.toggle()
            label = covered ? "主体遮挡" : "解除遮挡"
        case .pose:
            guard versionMatches else { return nil }
            if gates.needsReview {
                gates.confirmAlignment(world: world)
                gates.observe(position, time: elapsed, world: world)
                label = "复核同一空间，从新点恢复"
            } else {
                gates.observe(nil, time: elapsed, world: world)
                label = "姿态丢失"
            }
        case .resetWorld:
            guard versionMatches else { return nil }
            world = UUID()
            gates.observe(nil, time: elapsed, world: world)
            label = "空间版本变更，旧路线失效"
        }
        aim()
        gates.updateSubject(visible: selected && subjectX != nil)
        return label
    }

    enum Action { case step, select, cover, pose, resetWorld }

    /// Replay at most 192 motion samples so occlusion and pose recovery match
    /// live playback. Stationary time changes only the beat between events.
    fileprivate func preview(at target: Int) -> Self {
        var copy = self
        while copy.frame < target && !copy.paused && !copy.arrived {
            copy.advance()
        }
        copy.frame = target
        return copy
    }
}

struct SyntheticRun {
    enum Phase { case rehearsal, playing, stopped }
    struct Event {
        let frame: SyntheticFrame
        let label: String
    }

    private(set) var phase = Phase.rehearsal
    private(set) var current: SyntheticFrame
    private(set) var events: [Event] = []
    var length: Int { events.last?.frame.frame ?? 0 }

    init(path: SyntheticFrame.Path = .straight) {
        current = SyntheticFrame(path: path)
    }

    private mutating func log(_ label: String) {
        events.append(Event(frame: current, label: label))
    }

    mutating func start() {
        guard phase == .rehearsal else { return }
        phase = .playing
        log("开始合成回放")
    }

    mutating func stop() {
        guard phase == .playing else { return }
        phase = .stopped
        log("停止回放")
    }

    mutating func apply(_ action: SyntheticFrame.Action) {
        guard phase == .playing || (phase == .rehearsal && action == .select) else { return }
        if let label = current.apply(action) { log(label) }
    }

    mutating func tick() {
        guard phase == .playing else { return }
        let before = current
        current.advance()
        if before.gates.count != current.gates.count { log("通过第 \(current.gates.count) 门") }
        if !before.arrived && current.arrived { log("到达终点，回放继续") }
    }

    mutating func seek(to frame: Int) {
        guard phase == .stopped else { return }
        let target = min(max(0, frame), length)
        guard let key = events.last(where: { $0.frame.frame <= target }) else { return }
        current = key.frame.preview(at: target)
    }
}
#endif
