import CoreGraphics
import Foundation

/// Endpoints are normalized pixel centers in the unmirrored input, y down.
/// Strength ranks edge support, not the probability of a horizon or a facade.
struct SceneLine: Equatable {
    let a: CGPoint
    let b: CGPoint
    let strength: Double
}

enum SceneLines {
    private static let angles = (0..<120).map { i -> (x: Double, y: Double) in
        let angle = Double(i) * .pi / 120
        return (cos(angle), sin(angle))
    }

    private struct Gradient {
        var x = 0
        var y = 0
        var power = 0
    }

    /// The caller supplies a tightly packed luma plane, normally 192 px on its
    /// long side. Bound memory and work before multiplying untrusted dimensions.
    static func detect(_ pixels: [UInt8], width: Int, height: Int) -> [SceneLine] {
        guard (12...256).contains(width), (12...256).contains(height),
              pixels.count == width * height else { return [] }
        let gradients = edges(pixels, width, height)
        let cx = Double(width - 1) / 2
        let cy = Double(height - 1) / 2
        let radius = Int(ceil(hypot(cx, cy) / 2)) + 2
        let bins = radius * 2 + 1
        var votes = [Int](repeating: 0, count: bins * angles.count)
        var edgeCount = 0
        for y in 2..<(height - 2) {
            for x in 2..<(width - 2) {
                let i = y * width + x
                let g = gradients[i]
                guard g.power > 0 else { continue }
                let stride = abs(g.x) >= abs(g.y) ? 1 : width
                guard g.power > gradients[i - stride].power, g.power >= gradients[i + stride].power else { continue }
                edgeCount += 1
                let angle = atan2(Double(g.y), Double(g.x))
                let center = Int((angle * Double(angles.count) / .pi).rounded())
                // Only vote for normals near the measured gradient. A small
                // angular fan tolerates stair steps on thin diagonal edges.
                for offset in -8...8 {
                    let index = (center + angles.count * 2 + offset) % angles.count
                    let n = angles[index]
                    let distance = (Double(x) - cx) * n.x + (Double(y) - cy) * n.y
                    let bin = Int((distance * 0.5).rounded()) + radius
                    votes[index * bins + bin] += 1
                }
            }
        }

        let minimum = max(12, max(width, height) / 7)
        guard edgeCount >= minimum else { return [] }
        var peaks: [(index: Int, count: Int)] = []
        for i in 1..<(votes.count - 1) {
            let count = votes[i]
            guard count >= max(8, minimum / 2), count > votes[i - 1], count >= votes[i + 1] else { continue }
            if i >= bins && votes[i - bins] > count { continue }
            if i + bins < votes.count && votes[i + bins] >= count { continue }
            peaks.append((i, count))
        }
        peaks.sort { $0.count > $1.count }
        var candidates: [Segment] = []
        for peak in peaks.prefix(64) {
            let n = angles[peak.index / bins]
            let distance = Double(peak.index % bins - radius) * 2 + cx * n.x + cy * n.y
            trace(gradients, width, height, normal: n, distance: distance,
                  minimum: minimum, into: &candidates)
        }

        // Merge the two edges of narrow strokes and neighboring vote peaks,
        // but preserve distinct parallel lines and disconnected segments.
        var kept: [Segment] = []
        for segment in candidates.sorted(by: { $0.strength > $1.strength }) {
            guard !kept.contains(where: { $0.overlaps(segment) }) else { continue }
            kept.append(segment)
            if kept.count == 18 { break }
        }
        func normalized(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, (p.x + 0.5) / Double(width))),
                    y: min(1, max(0, (p.y + 0.5) / Double(height))))
        }
        return kept.map { SceneLine(a: normalized($0.a), b: normalized($0.b), strength: $0.strength) }
    }

    private static func edges(_ pixels: [UInt8], _ w: Int, _ h: Int) -> [Gradient] {
        // Separable [1, 2, 1] smoothing. Keep the scale factor 16 throughout.
        var row = [Int](repeating: 0, count: pixels.count)
        var smooth = row
        for i in 1..<(pixels.count - 1) {
            row[i] = Int(pixels[i - 1]) + 2 * Int(pixels[i]) + Int(pixels[i + 1])
        }
        for i in w..<(pixels.count - w) {
            smooth[i] = row[i - w] + 2 * row[i] + row[i + w]
        }
        var result = [Gradient](repeating: Gradient(), count: pixels.count)
        let threshold = 16 * 14
        for y in 2..<(h - 2) {
            for x in 2..<(w - 2) {
                let i = y * w + x
                let dx = smooth[i + 1] - smooth[i - 1]
                let dy = smooth[i + w] - smooth[i - w]
                let power = dx * dx + dy * dy
                if power >= threshold * threshold {
                    result[i] = Gradient(x: dx, y: dy, power: power)
                }
            }
        }
        return result
    }

    // A vote peak describes an infinite line. Sample a narrow band along its
    // major axis and fit only runs with dense, same-polarity gradient support.
    private static func trace(_ gradient: [Gradient], _ w: Int, _ h: Int,
                              normal n: (x: Double, y: Double), distance: Double,
                              minimum: Int, into candidates: inout [Segment]) {
        let horizontal = abs(n.y) >= abs(n.x)
        let major = horizontal ? w : h
        let minor = horizontal ? h : w
        let divisor = horizontal ? n.y : n.x
        let slope = -(horizontal ? n.x : n.y) / divisor
        let intercept = distance / divisor
        var positive = Run(), negative = Run()
        for t in 2..<(major - 2) {
            let center = Int((slope * Double(t) + intercept).rounded())
            let lower = max(2, center - 3)
            let upper = min(minor - 3, center + 3)
            guard lower <= upper else { continue }
            var high = 0.0, low = 0.0
            var hi = 0, lo = 0
            for v in lower...upper {
                let g = gradient[horizontal ? t + v * w : v + t * w]
                guard g.power > 0 else { continue }
                let dot = Double(g.x) * n.x + Double(g.y) * n.y
                let cross = Double(g.x) * n.y - Double(g.y) * n.x
                guard abs(cross) <= 0.32 * abs(dot) else { continue }
                if dot > high { high = dot; hi = v }
                if -dot > low { low = -dot; lo = v }
            }
            if high > 0 {
                if t - positive.last > 3 {
                    positive.finish(horizontal, minimum, max(w, h), &candidates)
                    positive = Run()
                }
                positive.add(t, hi, high)
            }
            if low > 0 {
                if t - negative.last > 3 {
                    negative.finish(horizontal, minimum, max(w, h), &candidates)
                    negative = Run()
                }
                negative.add(t, lo, low)
            }
        }
        positive.finish(horizontal, minimum, max(w, h), &candidates)
        negative.finish(horizontal, minimum, max(w, h), &candidates)
    }

    private struct Run {
        var first = 0, last = 0, count = 0
        var x = 0, y = 0, xx = 0, xy = 0, yy = 0
        var magnitude = 0.0

        mutating func add(_ t: Int, _ v: Int, _ response: Double) {
            if count == 0 { first = t }
            last = t
            count += 1
            x += t; y += v
            xx += t * t; xy += t * v; yy += v * v
            magnitude += response
        }

        func finish(_ horizontal: Bool, _ minimum: Int, _ longest: Int, _ result: inout [Segment]) {
            let span = last - first + 1
            guard span >= minimum, count * 5 >= span * 4 else { return }
            let slope = Double(count * xy - x * y) / Double(count * xx - x * x)
            let residual = (Double(count * yy - y * y) - slope * Double(count * xy - x * y))
                / Double(count * count)
            guard residual <= 0.64 else { return }
            let offset = (Double(y) - slope * Double(x)) / Double(count)
            func point(_ t: Double) -> CGPoint {
                let v = slope * t + offset
                return horizontal ? CGPoint(x: t, y: v) : CGPoint(x: v, y: t)
            }
            let length = hypot(1, slope) * Double(span - 1)
            let coverage = Double(count) / Double(span)
            let contrast = min(1, magnitude / (Double(count) * 16 * 85))
            let extent = min(1, length / (0.7 * Double(longest)))
            let score = coverage * (0.25 + 0.75 * extent) * (0.55 + 0.45 * contrast)
            result.append(Segment(a: point(Double(first)), b: point(Double(last)),
                                  length: length, strength: score))
        }
    }

    private struct Segment {
        let a: CGPoint
        let b: CGPoint
        let length: Double
        let strength: Double

        func overlaps(_ other: Segment) -> Bool {
            let x = (b.x - a.x) / length, y = (b.y - a.y) / length
            let dx = other.b.x - other.a.x, dy = other.b.y - other.a.y
            guard abs(x * dy - y * dx) < 0.08 * other.length else { return false }
            let middleX = (other.a.x + other.b.x - a.x - b.x) * 0.5
            let middleY = (other.a.y + other.b.y - a.y - b.y) * 0.5
            return abs(x * middleY - y * middleX) < 4.8
                && abs(x * middleX + y * middleY) < 0.5 * max(length, other.length)
        }
    }
}
