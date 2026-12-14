import CoreGraphics
import Observation

/// Reviews a reduced copy of the finished photo. Never samples the live viewfinder.
@MainActor
@Observable
final class ShotReview {
    private(set) var latest: CGImage?
    private(set) var message: String?
    @ObservationIgnored private var newestID: Int64?
    @ObservationIgnored private(set) var pending: Task<Void, Never>?

    // The id is assigned at shutter time, not in file-completion order.
    func add(_ id: Int64, image: CGImage) {
        if let newestID, id <= newestID { return }
        clear()
        newestID = id
        latest = image
        pending = Task.detached(priority: .utility) { [weak self] in
            let hint = Self.inspect(image)
            guard !Task.isCancelled else { return }
            await self?.finish(id, hint: hint)
        }
    }

    func clear() {
        pending?.cancel()
        pending = nil
        latest = nil
        message = nil
        // Preserve the high-water mark so delayed callbacks cannot revive old photos.
    }

    private func finish(_ id: Int64, hint: String?) {
        guard !Task.isCancelled, newestID == id, latest != nil else { return }
        message = hint
        pending = nil
    }

    nonisolated private static func inspect(_ image: CGImage) -> String? {
        let side = 64
        guard !Task.isCancelled, let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        defer { withExtendedLifetime(context) {} }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let rowBytes = context.bytesPerRow
        var meter = SignalMeter()
        for y in 0..<side {
            guard !Task.isCancelled else { return nil }
            for x in 0..<side {
                let index = y * rowBytes + x * 4
                _ = meter.record(blue: bytes[index], green: bytes[index + 1], red: bytes[index + 2])
            }
        }
        // Heuristics for review only. A bright or dark rendering may be intentional.
        let light = meter.metrics
        switch (light.nearWhite >= 0.15, light.nearBlack >= 0.40) {
        case (true, true): return "请检查缩略图中的明暗细节"
        case (true, false): return "请检查缩略图中的高光细节"
        case (false, true): return "请检查缩略图中的暗部细节"
        default: return nil
        }
    }
}
