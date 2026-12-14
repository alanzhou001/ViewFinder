import Foundation

/// Synthetic, tightly packed luma planes. Origin at top left, normalized pixel centers.
enum SceneFixtures {
    private static func plane(_ width: Int, _ height: Int,
                              shade: (Double, Double, Double) -> Double) -> [UInt8] {
        let w = Double(width), h = Double(height)
        return (0..<(width * height)).map { index in
            let x = (Double(index % width) + 0.5) / w
            let y = (Double(index / width) + 0.5) / h
            return UInt8(clamping: Int(shade(x, y, w / h).rounded()))
        }
    }

    static func shore(width: Int, height: Int) -> [UInt8] {
        plane(width, height) { x, y, aspect in
            // The sun, reflections and headlands do not share the waterline's slope.
            let sun = (x - 0.71) * aspect
            if y < 0.45 {
                if hypot(sun, y - 0.26) < 0.067 { return 255 }
                if y > 0.36 + 0.53 * x + 0.013 * sin(38 * x) { return 105 }
                return 128 + 213 * y
            }
            if y > 0.92 - 0.21 * x + 0.027 * sin(11 * x) { return 38 + 21 * x }
            let ripple = sin(230 * y + 2 * sin(28 * x + 73 * y))
            let reflection = exp(-sun * sun * 104) * (56 + 38 * ripple)
            return 149 - 112 * y + 10 * ripple + reflection
        }
    }

    static func facade(width: Int, height: Int) -> [UInt8] {
        plane(width, height) { x, y, aspect in
            // An expanding bay gives the outer edges equal and opposite pixel slopes.
            let halfWidth = 0.18 + 0.14 * (y - 0.12) / aspect
            let u = (x - 0.5) / halfWidth
            if y < 0.12 || abs(u) > 1 { return 149 + 82 * y }
            if y < 0.14 { return 37 }
            if abs(u) < 0.23 && y > 0.84 { return 28 }
            let floor = sqrt(1 + (y - 0.14) * 3.35) * 10
            let bay = (u + 1) * 2.5
            if abs(floor - floor.rounded()) < 0.29 && abs(bay - bay.rounded()) > 0.19 {
                return 92 - 58 * y + 12 * u
            }
            return u > 0.9 ? 51 : 107 - 25 * y
        }
    }

    static func street(width: Int, height: Int) -> [UInt8] {
        plane(width, height) { x, y, aspect in
            // Road edges and a painted lane converge just above the visible street.
            let depth = y - 0.37
            let lane = (x - 0.57) / max(0.001, depth)
            if depth > 0.025 {
                if depth > 0.10 && abs(lane + 0.42) < 0.036 { return 232 }
                if lane > -0.83 && lane < 0.65 { return 58 + 24 * depth }
                return 175 - 38 * depth
            }
            let column = x * 12 * aspect
            let block = column.rounded(.down)
            let roof = 0.21 + 0.08 * sin(block * 0.484) + 0.1 * sin(x * 3)
            if y > roof {
                let row = y * 42
                if abs(column - column.rounded()) > 0.26 && abs(row - row.rounded()) > 0.29 { return 159 }
                return 69 + 13 * cos(block * 4)
            }
            return 149 + 205 * y
        }
    }
}
