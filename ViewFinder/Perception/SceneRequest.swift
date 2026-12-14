#if DEBUG
import AVFoundation

/// Back camera, already rotated like the preview. Analyze only the portion
/// visible inside resizeAspectFill. Do not send, retain or reorient the buffer.
struct SceneRequest: Equatable {
    let goal: SceneGoal
    let viewport: CGSize
    let configuration: UInt64

    func analyze(_ buffer: CVPixelBuffer, aperture: CGRect? = nil) -> SceneCue? {
        guard let plane = sample(buffer, aperture: aperture) else { return nil }
        let lines = SceneLines.detect(plane.data, width: plane.width, height: plane.height)
        return LandscapeGuide.evaluate(lines, aspect: viewport.width / viewport.height, goal: goal)
    }

    private func sample(_ buffer: CVPixelBuffer, aperture: CGRect? = nil) -> (data: [UInt8], width: Int, height: Int)? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              let mapping = PreviewMapping(source: .init(width: w, height: h), viewport: viewport, mirrored: false, aperture: aperture),
              mapping.drawn.width.isFinite, mapping.drawn.height.isFinite else { return nil }
        let width = Int((192 * (viewport.width / max(viewport.width, viewport.height))).rounded())
        let height = Int((192 * (viewport.height / max(viewport.width, viewport.height))).rounded())
        guard min(width, height) >= 12, CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let pitch = CVPixelBufferGetBytesPerRow(buffer)
        func coordinates(_ count: Int, _ pixels: Int, _ offset: CGFloat, _ fraction: CGFloat) -> [(Int, Int)] {
            let step = Double(pixels) * fraction / Double(count)
            let origin = max(0, Double(pixels) * offset)
            return (0..<count).map { i in
                let start = origin + Double(i) * step
                return (min(pixels - 1, Int(start + step * 0.25)), min(pixels - 1, Int(start + step * 0.75)))
            }
        }
        let columns = coordinates(width, w, mapping.visible.minX, mapping.visible.width)
        let rows = coordinates(height, h, mapping.visible.minY, mapping.visible.height)
        func luma(_ row: UnsafePointer<UInt8>, _ x: Int) -> Int {
            let i = x * 4
            return 19 * Int(row[i]) + 183 * Int(row[i + 1]) + 54 * Int(row[i + 2])
        }
        var data = [UInt8]()
        data.reserveCapacity(width * height)
        for (a, b) in rows {
            let one = base.advanced(by: a * pitch).assumingMemoryBound(to: UInt8.self)
            let two = base.advanced(by: b * pitch).assumingMemoryBound(to: UInt8.self)
            for (x, y) in columns {
                let total = luma(one, x) + luma(one, y) + luma(two, x) + luma(two, y)
                data.append(UInt8(total >> 10))
            }
        }
        return (data, width, height)
    }
}
#endif
