import CoreGraphics
import CoreVideo
import Foundation

/// Natural detail in one orientation-corrected frame. No file paths, no EXIF,
/// no camera pool buffers. Coordinates refer to the full, unmirrored image.
struct PhotoRegistration {
    struct Pair {
        let source: CGPoint
        let observed: CGPoint
    }

    let width, height: Int
    private let luma: [UInt8]

    init?(source: SubjectImage) {
        let buffer = source.pixels
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard w >= 96, h >= 96, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let scale = min(1, 192.0 / Double(max(w, h)))
        width = Int((Double(w) * scale).rounded())
        height = Int((Double(h) * scale).rounded())
        guard min(width, height) >= 96 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height)
        for j in 0..<height {
            let y = min(h - 2, Int((Double(j) + 0.5) / scale - 0.5))
            for i in 0..<width {
                let x = min(w - 2, Int((Double(i) + 0.5) / scale - 0.5))
                let p = base.advanced(by: stride * y + 4 * x)
                let y0 = Int(p[1]) + Int(p[5])
                let y1 = Int(p[stride + 1]) + Int(p[stride + 5])
                bytes.append(UInt8((y0 + y1) / 4))
            }
        }
        luma = bytes
    }

    init?(image: CGImage, width: Int, height: Int) {
        guard (96...256).contains(width), (96...256).contains(height),
              abs(Double(image.width) / Double(image.height) - Double(width) / Double(height)) < 0.012 else { return nil }
        self.width = width
        self.height = height
        var bytes = [UInt8](repeating: 0, count: width * height)
        let success = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { return nil }
        luma = bytes
    }

    // Sample patches independently of the inertial measurement. Reject flat
    // regions, ambiguous repeated structure, and search-window boundary hits.
    func matches(in other: Self, radius: Int = 7) -> [Pair] {
        guard width == other.width, height == other.height, (3...12).contains(radius) else { return [] }
        let margin = radius + 7
        var points = [Pair]()
        for row in 0..<5 {
            for col in 0..<5 {
                if Task.isCancelled { return [] }
                let x = margin + col * (width - 1 - 2 * margin) / 4
                let y = margin + row * (height - 1 - 2 * margin) / 4
                var source = [Double]()
                for j in -3...3 {
                    for i in -3...3 { source.append(Double(luma[(y + j * 2) * width + x + i * 2])) }
                }
                let mean = source.reduce(0,+) / 49
                source = source.map { $0 - mean }
                let energy = source.reduce(0) { $0 + $1 * $1 }
                guard energy > 49 * 14 * 14 else { continue }
                var best = -1.0, bx = 0, by = 0
                var scores = [(Int, Int, Double)]()
                for dy in -radius...radius {
                    for dx in -radius...radius {
                        var sum = 0.0, squares = 0.0, dot = 0.0, k = 0
                        for v in -3...3 {
                            let offset = (y + dy + 2 * v) * width + x + dx
                            for u in -3...3 {
                                let value = Double(other.luma[offset + 2 * u])
                                sum += value
                                squares += value * value
                                dot += value * source[k]
                                k += 1
                            }
                        }
                        let variance = squares - sum * sum / 49
                        guard variance > 49 * 10 * 10 else { continue }
                        let score = dot / sqrt(energy * variance)
                        if score > best { best = score; bx = dx; by = dy }
                        scores.append((dx, dy, score))
                    }
                }
                guard best >= 0.84, abs(bx) < radius, abs(by) < radius,
                      !scores.contains(where: { (abs($0.0 - bx) > 2 || abs($0.1 - by) > 2) && $0.2 > best - 0.075 }) else { continue }
                func normalized(_ x: Int, _ y: Int) -> CGPoint {
                    CGPoint(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height))
                }
                points.append(Pair(source: normalized(x, y), observed: normalized(x + bx, y + by)))
            }
        }
        return points
    }

    static func spread(_ pairs: [Pair]) -> Bool {
        var quadrants = Set<Int>()
        for pair in pairs {
            let p = pair.source
            if abs(p.x - 0.5) > 0.12 && abs(p.y - 0.5) > 0.12 {
                quadrants.insert((p.x < 0.5 ? 0 : 1) + (p.y < 0.5 ? 0 : 2))
            }
        }
        return pairs.count >= 8 && quadrants.count == 4
    }
}

struct RegistrationError {
    let matches: Int
    let covered: Bool
    let maxX, maxY: Double
    var accepted: Bool { covered && max(maxX, maxY) <= 0.015 }
    var detail: String {
        guard matches > 0 else { return "无唯一匹配 · 请对准有细节的静态场景" }
        return String(format: "%d 处 · 最大偏差 横 %.2f%% 纵 %.2f%% · ", matches, maxX * 100, maxY * 100)
            + (accepted ? "覆盖通过" : covered ? "误差过大" : "分布不足")
    }

    init(_ pairs: [PhotoRegistration.Pair]) {
        matches = pairs.count
        covered = PhotoRegistration.spread(pairs)
        maxX = pairs.map { abs($0.observed.x - $0.source.x) }.max() ?? 0
        maxY = pairs.map { abs($0.observed.y - $0.source.y) }.max() ?? 0
    }
}
