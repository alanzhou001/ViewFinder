import CoreVideo
import Foundation

extension SubjectImage {
    var cleanBounds: CGRect? {
        let full = CGRect(origin: .zero, size: size)
        guard !aperture.isEmpty, full.contains(aperture) else { return nil }
        return CGRect(x: aperture.minX / size.width, y: aperture.minY / size.height,
                      width: aperture.width / size.width, height: aperture.height / size.height)
    }
}

/// All coordinates are relative to the entire upright BGRA frame. The lock
/// and pointer are confined to this synchronous read, even during recovery.
private struct TexturePlane {
    let bytes: UnsafePointer<UInt8>
    let pitch: Int
    let width: CGFloat
    let height: CGFloat
    let bounds: CGRect

    static func read<T>(_ image: SubjectImage, _ body: (TexturePlane) -> T?) -> T? {
        let pixels = image.pixels
        guard let bounds = image.cleanBounds,
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let pitch = CVPixelBufferGetBytesPerRow(pixels)
        guard pitch >= 4 * width else { return nil }
        return body(TexturePlane(bytes: UnsafePointer(bytes), pitch: pitch, width: CGFloat(width),
                                 height: CGFloat(height), bounds: bounds))
    }

    @inline(__always)
    func pixel(_ x: CGFloat, _ y: CGFloat) -> TextureCell? {
        guard x >= bounds.minX, x < bounds.maxX, y >= bounds.minY, y < bounds.maxY else { return nil }
        let i = Int(x * width), j = Int(y * height)
        guard i < Int(width), j < Int(height) else { return nil }
        let p = bytes.advanced(by: j * pitch + 4 * i)
        let b = Int(p[0]), g = Int(p[1]), r = Int(p[2])
        return TextureCell(luma: (r + 2 * g + b) / 4, red: r - g, blue: b - g)
    }

    // A single sample on a hard edge can flip by 255 with a subpixel
    // motion. Average a small footprint for the reference and final check.
    func sample(_ x: CGFloat, _ y: CGFloat, dx: CGFloat, dy: CGFloat) -> TextureCell? {
        let u = dx * 0.19, v = dy * 0.19
        guard let a = pixel(x - u, y - v), let b = pixel(x + u, y - v),
              let c = pixel(x - u, y + v), let d = pixel(x + u, y + v) else { return nil }
        return TextureCell(luma: (a.luma + b.luma + c.luma + d.luma) / 4,
                           red: (a.red + b.red + c.red + d.red) / 4,
                           blue: (a.blue + b.blue + c.blue + d.blue) / 4)
    }
}

private struct TextureCell {
    let luma: Int
    let red: Int
    let blue: Int
}

/// Fixed original descriptor. Never learn the occluder, clipped edges or a
/// new background. Search in full-box coordinates, skipping invisible cells.
struct SubjectFeatures {
    private static let side = 12
    private let cells: [TextureCell]
    private let seed: CGPoint
    let box: CGRect

    init?(_ image: SubjectImage, box: CGRect, anchor: CGPoint) {
        guard box.contains(anchor), image.cleanBounds?.contains(box) == true else { return nil }
        let seed = CGPoint(x: (anchor.x - box.minX) / box.width, y: (anchor.y - box.minY) / box.height)
        let n = Self.side
        let sampled: [TextureCell]? = TexturePlane.read(image) { plane in
            guard min(box.width * plane.width, box.height * plane.height) >= CGFloat(n) else { return nil }
            var cells = [TextureCell]()
            let dx = box.width / CGFloat(n), dy = box.height / CGFloat(n)
            var horizontal = 0, vertical = 0
            var low = 255, high = 0
            for row in 0..<n {
                for col in 0..<n {
                    let u = (CGFloat(col) + 0.5) / CGFloat(n), v = (CGFloat(row) + 0.5) / CGFloat(n)
                    let x = box.minX + (CGFloat(col) + 0.5) * dx
                    let y = box.minY + (CGFloat(row) + 0.5) * dy
                    guard let p = plane.sample(x, y, dx: dx, dy: dy) else { return nil }
                    if col > 0, abs(p.luma - cells[cells.count - 1].luma) >= 16 { horizontal += 1 }
                    if row > 0, abs(p.luma - cells[cells.count - n].luma) >= 16 { vertical += 1 }
                    if abs(u - seed.x) <= 0.18, abs(v - seed.y) <= 0.18 {
                        high = max(high, p.luma)
                        low = min(low, p.luma)
                    }
                    cells.append(p)
                }
            }
            guard horizontal >= 7, vertical >= 7, high - low >= 22 else { return nil }
            return cells
        }
        guard let sampled else { return nil }
        cells = sampled
        self.box = box
        self.seed = seed
    }

    /// A tap without a reliable mask may establish a small local landmark.
    /// Never replace a manual box or an explicitly refined mask this way.
    static func local(_ image: SubjectImage, at point: CGPoint) -> Self? {
        guard let bounds = image.cleanBounds, bounds.contains(point) else { return nil }
        let short = min(image.size.width, image.size.height)
        for fraction: CGFloat in [0.15, 0.09, 0.22] {
            let w = short * fraction / image.size.width, h = short * fraction / image.size.height
            let x = max(bounds.minX, min(point.x - w / 2, bounds.maxX - w))
            let y = max(bounds.minY, min(point.y - h / 2, bounds.maxY - h))
            let patch = CGRect(x: x, y: y, width: w, height: h)
            if let features = Self(image, box: patch, anchor: point) { return features }
        }
        return nil
    }

    func anchor(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + seed.x * rect.width, y: rect.minY + seed.y * rect.height)
    }

    private struct Candidate {
        var rect: CGRect
        var cost: Double
    }

    /// Bounded sparse search followed by dense, exposure-normalized
    /// correlation and chroma checks at distinct local minima.
    private func cost(_ rect: CGRect, in plane: TexturePlane, dense: Bool, strict: Bool) -> Double? {
        let n = Self.side, step = dense ? 1 : 2
        let dx = rect.width / CGFloat(n), dy = rect.height / CGFloat(n)
        var count = 0, error = 0, color = 0, aa = 0, bb = 0, ab = 0, a = 0, b = 0
        var minDelta = 255, maxDelta = -255, maxColor = 0
        for row in stride(from: 0, to: n, by: step) {
            let y = rect.minY + (CGFloat(row) + 0.5) * dy
            for col in stride(from: 0, to: n, by: step) {
                let x = rect.minX + (CGFloat(col) + 0.5) * dx
                let value = dense ? plane.sample(x, y, dx: dx, dy: dy) : plane.pixel(x, y)
                guard let p = value else { continue }
                let q = cells[row * n + col]
                let d = p.luma - q.luma
                count += 1
                error += abs(d)
                if dense {
                    let c = abs(p.red - q.red) + abs(p.blue - q.blue)
                    maxColor = max(maxColor, c)
                    color += c
                    minDelta = min(minDelta, d)
                    maxDelta = max(maxDelta, d)
                    a += p.luma
                    b += q.luma
                    aa += p.luma * p.luma
                    bb += q.luma * q.luma
                    ab += p.luma * q.luma
                }
            }
        }
        let total = n * n / (step * step)
        guard count * 10 >= total * (strict ? 5 : 4) else { return nil }
        let meanError = Double(error) / Double(count)
        guard dense else { return meanError }
        let av = count * aa - a * a, bv = count * bb - b * b
        guard min(av, bv) >= 64 * count * count else { return nil }
        let correlation = Double(count * ab - a * b) / sqrt(Double(av) * Double(bv))
        let chroma = Double(color) / Double(count)
        let gain = Double(av) / Double(bv)
        let shift = (a - b) / count
        let peak = max(maxDelta - shift, shift - minDelta)
        guard correlation >= (strict ? 0.95 : 0.86), abs(shift) <= (strict ? 25 : 40),
              (0.40...2.25).contains(gain), chroma < (strict ? 18 : 32),
              maxColor < (strict ? 80 : 125), peak < (strict ? 64 : 112) else { return nil }
        return (1 - correlation) * 100 + 0.2 * meanError + 0.1 * chroma
    }

    enum Result { case match(CGRect), missing, ambiguous }

    func search(_ image: SubjectImage, from last: CGRect, strict: Bool, proposal: CGRect?) -> Result {
        TexturePlane.read(image) { plane in
            let radius = strict ? 9 : 5
            let step: CGFloat = 1.0 / 16
            var coarse = [Candidate]()
            func offer(_ rect: CGRect) {
                if let score = cost(rect, in: plane, dense: false, strict: strict) {
                    coarse.append(Candidate(rect: rect, cost: score))
                }
            }
            // Stable tie ordering favors the last location on a flat minimum.
            offer(last)
            for j in -radius...radius {
                for i in -radius...radius where i != 0 || j != 0 {
                    offer(last.offsetBy(dx: CGFloat(i) * step * last.width, dy: CGFloat(j) * step * last.height))
                }
            }
            // Vision can shrink its proposal as the object nears an edge.
            // First test its translation at the last verified full size.
            // A competing scale must improve dense evidence, not merely tie
            // on the sparse grid and suppress a correct translation.
            var scaled: Candidate?
            if let proposal, SubjectIdentity.overlaps(last, proposal, minimum: 0.46),
               (0.85...1.18).contains(proposal.width / last.width),
               (0.85...1.18).contains(proposal.height / last.height) {
                offer(last.offsetBy(dx: proposal.midX - last.midX, dy: proposal.midY - last.midY))
                if let score = cost(proposal, in: plane, dense: true, strict: strict) {
                    let change = abs(proposal.width / last.width - 1) + abs(proposal.height / last.height - 1)
                    scaled = Candidate(rect: proposal, cost: score + 40 * Double(change))
                }
            }
            var chosen = [CGRect](), matches = [Candidate]()
            if let score = cost(last, in: plane, dense: true, strict: strict) {
                matches.append(Candidate(rect: last, cost: score))
            }
            for candidate in coarse.sorted(by: { $0.cost < $1.cost }) {
                if chosen.contains(where: { SubjectIdentity.overlaps($0, candidate.rect, minimum: 0.77) }) { continue }
                chosen.append(candidate.rect)
                var best = candidate
                for delta: CGFloat in [step / 2, step / 4, step / 8] {
                    let rect = best.rect
                    for j in -1...1 {
                        for i in -1...1 where i != 0 || j != 0 {
                            let next = rect.offsetBy(dx: CGFloat(i) * delta * rect.width,
                                                     dy: CGFloat(j) * delta * rect.height)
                            if let score = cost(next, in: plane, dense: false, strict: strict), score < best.cost {
                                best = Candidate(rect: next, cost: score)
                            }
                        }
                    }
                }
                if let score = cost(best.rect, in: plane, dense: true, strict: strict) {
                    matches.append(Candidate(rect: best.rect, cost: score))
                }
                if chosen.count == 8 { break }
            }
            if let scaled { matches.append(scaled) }
            guard let best = matches.min(by: { $0.cost < $1.cost }) else { return .missing }
            if matches.contains(where: { $0.cost <= best.cost + 2 &&
                !SubjectIdentity.overlaps($0.rect, best.rect, minimum: 0.62) }) { return .ambiguous }
            // Search a wider margin to detect competitors, not to authorize
            // a larger jump after a gap. A crossing cannot become a valid
            // track just because it caused the previous observation to fail.
            guard SubjectIdentity.overlaps(last, best.rect, minimum: strict ? 0.50 : 0.46) else { return .missing }
            return .match(best.rect)
        } ?? .missing
    }
}
