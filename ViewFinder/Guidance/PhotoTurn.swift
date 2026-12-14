import Foundation
import CoreGraphics

/// H002 uses an upright, unmirrored frame. Positive angles describe the
/// rotation of the phone, opposite to the apparent motion of a fixed subject.
struct PhotoRayModel: Equatable {
    let dimensions: CGSize
    let fx, fy, cx, cy: Double
    let visible: CGRect

    init?(dimensions: CGSize, fx: Double, fy: Double, cx: Double, cy: Double,
          visible: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), mirrored: Bool = false) {
        guard !mirrored, [dimensions.width, dimensions.height, fx, fy, visible.width, visible.height]
                .allSatisfy({ $0.isFinite && $0 > 0 }),
              (0..<dimensions.width).contains(cx), (0..<dimensions.height).contains(cy),
              CGRect(x: -1e-6, y: -1e-6, width: 1.000002, height: 1.000002).contains(visible) else { return nil }
        self.dimensions = dimensions
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.visible = visible
    }

    func matches(_ other: Self) -> Bool {
        dimensions == other.dimensions && visible == other.visible &&
            abs(fx / other.fx - 1) < 0.005 && abs(fy / other.fy - 1) < 0.005 &&
            abs(cx - other.cx) <= 2 && abs(cy - other.cy) <= 2
    }

    private func ray(_ p: CGPoint) -> CGPoint {
        CGPoint(x: ((visible.minX + visible.width * p.x) * dimensions.width - cx) / fx,
                y: ((visible.minY + visible.height * p.y) * dimensions.height - cy) / fy)
    }

    func project(_ p: CGPoint, by turn: PhotoTurn) -> CGPoint? {
        guard Self.unit.contains(p), turn.degrees.isFinite else { return nil }
        let a = ray(p)
        let d = turn.degrees * .pi / 180
        let u = turn.horizontal ? a.x : a.y
        let v = turn.horizontal ? a.y : a.x
        let z = cos(d) + u * sin(d)
        guard z > 0 else { return nil }
        let m = (u * cos(d) - sin(d)) / z
        let n = v / z
        let point = CGPoint(x: (((turn.horizontal ? m : n) * fx + cx) / dimensions.width - visible.minX) / visible.width,
                            y: (((turn.horizontal ? n : m) * fy + cy) / dimensions.height - visible.minY) / visible.height)
        return Self.unit.contains(point) ? point : nil
    }

    private static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    func solve(_ at: CGPoint, to target: CGPoint, horizontal: Bool) -> PhotoTurn? {
        guard Self.unit.contains(at), Self.unit.contains(target) else { return nil }
        let p = ray(at), q = ray(target)
        let a = horizontal ? p.x : p.y, b = horizontal ? q.x : q.y
        let d = atan(a) - atan(b)
        guard d.isFinite, abs(d - atan2(a - b, 1 + a * b)) < 1e-8 else { return nil }
        return PhotoTurn(horizontal: horizontal, degrees: d * 180 / .pi)
    }

    func proposal(from point: CGPoint, to target: CGPoint, reserve: Double) -> PhotoTurn? {
        guard (0...0.02).contains(reserve) else { return nil }
        let options = [true, false].compactMap { axis -> PhotoTurn? in
            guard let turn = solve(point, to: target, horizontal: axis),
                  (1.0...16.0).contains(abs(turn.degrees)), let end = project(point, by: turn) else { return nil }
            let error = hypot(end.x - target.x, end.y - target.y)
            guard error + reserve <= 0.035, error + reserve < hypot(point.x - target.x, point.y - target.y) else { return nil }
            return turn
        }
        return options.count == 1 ? options.first : nil
    }

    func angularGap(_ at: CGPoint, to target: CGPoint) -> Double? {
        guard Self.unit.contains(at), Self.unit.contains(target) else { return nil }
        let p = ray(at), q = ray(target)
        let cosine = (1 + p.x * q.x + p.y * q.y) / sqrt((1 + p.x * p.x + p.y * p.y) * (1 + q.x * q.x + q.y * q.y))
        guard cosine.isFinite else { return nil }
        return acos(Double(min(1, max(-1, cosine)))) * 180 / .pi
    }
}

struct PhotoTurn: Equatable {
    let horizontal: Bool
    let degrees: Double
    var direction: String { horizontal ? (degrees > 0 ? "右转" : "左转") : (degrees > 0 ? "下俯" : "上仰") }
    var symbol: String { horizontal ? (degrees > 0 ? "arrow.right" : "arrow.left") : (degrees > 0 ? "arrow.down" : "arrow.up") }
}

struct PhotoMotion {
    let time: Double
    let right, down, roll: Double
    let acceleration: Double

    // Device coordinates are fixed to portrait. Rotate the apparent screen axes
    // with the analysis buffer, including landscape with orientation lock.
    static func sample(time: Double, x: Double, y: Double, z: Double, acceleration: Double, rotation: Double) -> Self {
        let a = (rotation - 90) * .pi / 180
        return Self(time: time, right: -y * cos(a) + x * sin(a),
                    down: -y * sin(a) - x * cos(a), roll: z, acceleration: acceleration)
    }

    static func between(_ rates: [Self], from start: Double, to end: Double) -> PhotoTurn? {
        guard end > start, end - start <= 0.2,
              let first = rates.lastIndex(where: { $0.time <= start }),
              let last = rates.firstIndex(where: { $0.time >= end }), last > first else { return nil }
        var x = 0.0, y = 0.0, roll = 0.0
        for i in first..<last {
            let a = rates[i], b = rates[i + 1]
            guard b.time > a.time, b.time - a.time <= 0.045,
                  max(a.acceleration, b.acceleration) < 0.09 else { return nil }
            let k = (min(b.time, end) - max(a.time, start)) * 90 / .pi
            x += (a.right + b.right) * k
            y += (a.down + b.down) * k
            roll += (abs(a.roll) + abs(b.roll)) * k
        }
        guard x.isFinite, y.isFinite, roll < 0.35, min(abs(x), abs(y)) < 0.35,
              max(abs(x), abs(y)) <= 5 else { return nil }
        let horizontal = abs(x) > abs(y)
        return PhotoTurn(horizontal: horizontal, degrees: horizontal ? x : y)
    }
}
