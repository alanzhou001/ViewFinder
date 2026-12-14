#if DEBUG
import CoreGraphics
import Foundation

/// Screen-space hypotheses only. No lens calibration, world pose or shutter action.
enum SceneGoal: String, CaseIterable, Identifiable {
    case automatic = "自动", horizon = "地平线", facade = "透视", leading = "引导线"
    var id: Self { self }

    var waiting: String {
        switch self {
        case .automatic: "寻找水平边界、建筑或道路"
        case .horizon: "让远处的水平边界进入画面"
        case .facade: "让建筑两侧的长边同时入画"
        case .leading: "寻找向远处汇聚的路沿或轨道"
        }
    }
}

struct SceneCue: Equatable {
    enum Feature: Equatable {
        case boundary
        case convergesUp, convergesDown, parallel
        case rays, intersection
    }

    let feature: Feature
    let edges: [SceneLine]
    let anchor: CGPoint
    var goal: SceneGoal {
        switch feature {
        case .boundary: .horizon
        case .convergesUp, .convergesDown, .parallel: .facade
        case .rays, .intersection: .leading
        }
    }

    func message(sky: Bool) -> String {
        switch feature {
        case .boundary:
            let line = edges[0]
            if abs(line.a.y - line.b.y) > 0.045 { return "水平边线倾斜 · 对照虚线检查" }
            return sky ? "多留天空 · 边线靠近下方虚线" : "多留前景 · 边线靠近上方虚线"
        case .convergesUp: return "上窄下宽 · 对照竖线，留住楼顶"
        case .convergesDown: return "上宽下窄 · 对照竖线，留住楼底"
        case .parallel: return "两侧近平行 · 检查上下留白"
        case .rays: return "沿两侧线条看向远处 · 保留前景"
        case .intersection: return "交点靠近虚框 · 注意保留远景"
        }
    }
}

/// Normalize by width and height only for display. Slopes are tested in pixels.
enum LandscapeGuide {
    static func evaluate(_ lines: [SceneLine], aspect: Double, goal: SceneGoal) -> SceneCue? {
        guard aspect.isFinite, aspect > 0 else { return nil }
        let usable = lines.prefix(18).filter {
            $0.strength >= 0.28 && $0.strength <= 1 &&
                [$0.a.x, $0.a.y, $0.b.x, $0.b.y].allSatisfy { (0...1).contains($0) }
        }
        let upright = usable.compactMap { VerticalSpan($0, aspect: aspect) }
        if goal == .leading { return leading(upright) }
        if goal == .facade { return facade(upright) }
        if goal == .horizon { return boundary(usable, aspect: aspect) }
        let road = leading(upright)
        if road?.feature == .intersection { return road }
        return facade(upright) ?? road ?? boundary(usable, aspect: aspect)
    }

    private static func boundary(_ lines: [SceneLine], aspect: Double) -> SceneCue? {
        let candidates = lines.filter {
            let dx = abs($0.a.x - $0.b.x)
            let y = ($0.a.y + $0.b.y) / 2
            return dx >= 0.56 && abs($0.a.y - $0.b.y) <= 0.16 * dx * aspect && (0.12...0.88).contains(y)
        }
        guard let edge = candidates.max(by: { $0.strength < $1.strength }) else { return nil }
        let y = edge.a.y + (0.5 - edge.a.x) * (edge.b.y - edge.a.y) / (edge.b.x - edge.a.x)
        // A railing or repeating facade with several credible heights is ambiguous.
        guard !candidates.contains(where: {
            $0 != edge && $0.strength >= 0.78 * edge.strength && abs(($0.a.y + $0.b.y) / 2 - y) > 0.055
        }) else { return nil }
        return SceneCue(feature: .boundary, edges: [edge], anchor: CGPoint(x: 0.5, y: y))
    }

    private struct VerticalSpan {
        let line: SceneLine
        let top, bottom: CGPoint
        let slope, pixelSlope: Double
        var height: Double { bottom.y - top.y }

        init?(_ edge: SceneLine, aspect: Double) {
            line = edge
            top = edge.a.y < edge.b.y ? edge.a : edge.b
            bottom = edge.a.y < edge.b.y ? edge.b : edge.a
            guard bottom.y - top.y >= 0.2 else { return nil }
            slope = (bottom.x - top.x) / (bottom.y - top.y)
            pixelSlope = slope * aspect
        }

        func x(_ y: Double) -> Double { top.x + (y - top.y) * slope }
    }

    private static func facade(_ spans: [VerticalSpan]) -> SceneCue? {
        let tall = spans.filter { $0.height >= 0.38 && abs($0.pixelSlope) <= 0.32 }
        var best: SceneCue?
        var score = 0.0
        for left in tall {
            for right in tall {
                let top = max(left.top.y, right.top.y), bottom = min(left.bottom.y, right.bottom.y)
                let upper = right.x(top) - left.x(top), lower = right.x(bottom) - left.x(bottom)
                guard bottom - top >= 0.32, min(upper, lower) >= 0.18 else { continue }
                let quality = (bottom - top) * (upper + lower) * min(left.line.strength, right.line.strength)
                guard quality > score else { continue }
                score = quality
                let change = (lower - upper) / max(lower, upper)
                let feature: SceneCue.Feature = abs(change) < 0.08 ? .parallel :
                    (change > 0 ? .convergesUp : .convergesDown)
                let y = (top + bottom) / 2
                best = SceneCue(feature: feature, edges: [left.line, right.line],
                                anchor: CGPoint(x: (left.x(y) + right.x(y)) / 2, y: y))
            }
        }
        return best
    }

    private static func leading(_ spans: [VerticalSpan]) -> SceneCue? {
        let foreground = spans.filter { $0.bottom.y >= 0.65 && $0.height >= 0.24 }
        var result: SceneCue?
        var score = 0.0
        for left in foreground where left.pixelSlope < -0.34 {
            for right in foreground where right.pixelSlope > 0.34 {
                let y = (left.x(0) - right.x(0)) / (right.slope - left.slope)
                let x = left.x(y)
                guard (0.09...0.91).contains(x), (0.1...0.67).contains(y),
                      y <= min(left.top.y, right.top.y) + 0.035,
                      left.top.y - y <= 1.25 * left.height, right.top.y - y <= 1.25 * right.height,
                      right.bottom.x - left.bottom.x > 0.38 else { continue }
                // Two rays alone do not corroborate a common vanishing point.
                let witness = foreground.first {
                    abs($0.x(y) - x) < 0.036 && $0.top.y + 0.035 >= y &&
                    abs($0.x(0.85) - left.x(0.85)) > 0.075 && abs($0.x(0.85) - right.x(0.85)) > 0.075
                }
                let quality = (witness == nil ? 0.0 : 1.0) +
                    min(left.line.strength, right.line.strength) * (right.bottom.x - left.bottom.x)
                guard quality > score else { continue }
                score = quality
                result = SceneCue(feature: witness == nil ? .rays : .intersection,
                                  edges: [left.line, right.line] + (witness.map { [$0.line] } ?? []),
                                  anchor: .init(x: x, y: y))
            }
        }
        return result
    }
}

/// Owned by one analyzer on the serial frame queue. Replaced on any viewport,
/// camera configuration or goal change. A missing observation revokes immediately.
struct SceneGate {
    private var last: SceneCue?
    private var previous = -Double.infinity

    mutating func accept(_ cue: SceneCue?, time: Double) -> SceneCue? {
        defer { last = cue; previous = time }
        guard let last, let cue, time > previous, time - previous <= 0.2,
              last.feature == cue.feature, abs(last.anchor.x - cue.anchor.x) <= 0.055,
              abs(last.anchor.y - cue.anchor.y) <= 0.055 else { return nil }
        for (a, b) in zip(last.edges, cue.edges) {
            let dx = a.b.x - a.a.x, dy = a.b.y - a.a.y
            let ex = b.b.x - b.a.x, ey = b.b.y - b.a.y
            guard abs(dx * ey - dy * ex) < 0.10 * hypot(dx, dy) * hypot(ex, ey) else { return nil }
            guard abs((a.a.x + a.b.x) - (b.a.x + b.b.x)) < 0.18,
                  abs((a.a.y + a.b.y) - (b.a.y + b.b.y)) < 0.18 else { return nil }
        }
        return cue
    }
}
#endif
