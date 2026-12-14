import Accelerate
import CoreVideo
import Foundation

/// An owned, immutable copy. Never retain an AVCapture pool buffer across an async request.
struct SubjectImage: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let time: TimeInterval
    let size: CGSize
    let aperture: CGRect

    init?(_ input: CVPixelBuffer, time: TimeInterval, aperture: CGRect) {
        let w = CVPixelBufferGetWidth(input), h = CVPixelBufferGetHeight(input)
        guard w > 0, h > 0, CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_32BGRA else { return nil }
        let scale = min(1, 640 / Double(max(w, h)))
        let width = Int((Double(w) * scale).rounded()), height = Int((Double(h) * scale).rounded())
        var copy: CVPixelBuffer?
        guard min(width, height) >= 16,
              CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &copy) == kCVReturnSuccess,
              let copy, CVPixelBufferLockBaseAddress(input, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(input, .readOnly) }
        guard CVPixelBufferLockBaseAddress(copy, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(copy, []) }
        func plane(_ image: CVPixelBuffer) -> vImage_Buffer {
            vImage_Buffer(data: CVPixelBufferGetBaseAddress(image), height: vImagePixelCount(CVPixelBufferGetHeight(image)),
                          width: vImagePixelCount(CVPixelBufferGetWidth(image)), rowBytes: CVPixelBufferGetBytesPerRow(image))
        }
        var src = plane(input), dst = plane(copy)
        guard src.data != nil, dst.data != nil,
              vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
        self.pixels = copy
        self.time = time
        self.size = CGSize(width: w, height: h)
        self.aperture = aperture
    }

    func patch(in box: CGRect) -> SubjectPatch? {
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
        guard CGRect(x: 0, y: 0, width: 1, height: 1).contains(box),
              box.width * CGFloat(w) >= 8, box.height * CGFloat(h) >= 8,
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let pitch = CVPixelBufferGetBytesPerRow(pixels)
        var cells: [Double] = []
        cells.reserveCapacity(64)
        for row in 0..<8 {
            for col in 0..<8 {
                var sum = 0
                for i in 0..<4 {
                    let u = (Double(col) + (i.isMultiple(of: 2) ? 0.25 : 0.75)) / 8
                    let v = (Double(row) + (i < 2 ? 0.25 : 0.75)) / 8
                    let x = Int((box.minX + u * box.width) * Double(w))
                    let y = Int((box.minY + v * box.height) * Double(h))
                    let p = bytes.advanced(by: y * pitch + x * 4)
                    sum += Int(p[0]) + 6 * Int(p[1]) + Int(p[2])
                }
                cells.append(Double(sum) / 32)
            }
        }
        return SubjectPatch(cells: cells)
    }
}

/// Compare with the original tap, never with a rolling template that could follow a drift.
struct SubjectPatch {
    private let mean: Double
    private let detail: [Double]
    private let contrast: Double

    init(cells: [Double]) {
        let average = cells.reduce(0, +) / Double(cells.count)
        mean = average
        detail = cells.map { $0 - average }
        contrast = sqrt(detail.reduce(0) { $0 + $1 * $1 } / Double(cells.count))
    }

    /// Independent evidence for a nearly stationary subject. The default
    /// Vision score can be low even for two identical, high-contrast frames.
    func unchanged(_ other: Self) -> Bool {
        guard contrast >= 12, abs(mean - other.mean) <= 6, detail.count == 64, other.detail.count == 64 else {
            return false
        }
        return zip(detail, other.detail).allSatisfy { abs($0 - $1) <= 8 }
    }

    func matches(_ other: Self, recovery: Bool) -> Bool {
        guard contrast >= 7, other.contrast >= 7, detail.count == other.detail.count,
              abs(mean - other.mean) < (recovery ? 28 : 48),
              (0.55...1.8).contains(contrast / other.contrast) else { return false }
        // A mostly unchanged background can conceal a swap in just two cells.
        // Recovery requires local agreement as well as whole-patch correlation.
        if recovery, zip(detail, other.detail).contains(where: {
            abs($0.0 / contrast - $0.1 / other.contrast) > 1.5
        }) { return false }
        let dot = zip(detail, other.detail).reduce(0.0) { $0 + $1.0 * $1.1 }
        return dot / (Double(detail.count) * contrast * other.contrast) >= (recovery ? 0.90 : 0.70)
    }
}

struct SubjectIdentity {
    let original: SubjectPatch
    private(set) var box: CGRect
    private(set) var time: TimeInterval
    private(set) var hidden = false

    static func current(_ time: TimeInterval, at now: TimeInterval) -> Bool {
        time.isFinite && now.isFinite && now >= time && now - time <= 0.2
    }

    static func overlaps(_ a: CGRect, _ b: CGRect, minimum: Double) -> Bool {
        let common = a.intersection(b)
        guard !a.isEmpty, !b.isEmpty, !common.isEmpty else { return false }
        let area = common.width * common.height
        return area / (a.width * a.height + b.width * b.height - area) >= minimum
    }

    mutating func confirmStationary(proposal: CGRect, confidence: Float, patch: SubjectPatch?,
                                    at stamp: TimeInterval) -> Bool {
        guard !hidden, stamp > time, Self.current(time, at: stamp), confidence >= 0.35,
              Self.overlaps(box, proposal, minimum: 0.82), let patch, original.unchanged(patch) else { return false }
        time = stamp
        return true
    }

    mutating func hide() { hidden = true }

    mutating func accept(_ next: CGRect, patch: SubjectPatch?, confidence: Float,
                         at stamp: TimeInterval, redetected: Bool) -> Bool {
        guard stamp > time, Self.current(time, at: stamp), confidence >= 0.7,
              !hidden || redetected, let patch, original.matches(patch, recovery: hidden || redetected),
              Self.overlaps(box, next, minimum: hidden ? 0.7 : 0.46),
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(next) else {
            hidden = true
            return false
        }
        time = stamp
        box = next
        hidden = false
        return true
    }
}
