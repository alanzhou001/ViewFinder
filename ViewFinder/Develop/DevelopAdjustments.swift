import Foundation

/// Values are expressed in the same units as the editing controls.
struct DevelopAdjustments: Equatable, Sendable {
    var exposure = 0.0
    var shadows = 0.0
    var highlights = 0.0
    var contrast = 0.0
    var warmth = 0.0
    var saturation = 0.0

    enum Parameter: String, CaseIterable, Identifiable {
        case exposure = "曝光", shadows = "阴影", highlights = "高光"
        case contrast = "对比", warmth = "冷暖", saturation = "饱和"
        var id: Self { self }
        var key: WritableKeyPath<DevelopAdjustments, Double> {
            switch self {
            case .exposure: return \.exposure
            case .shadows: return \.shadows
            case .highlights: return \.highlights
            case .contrast: return \.contrast
            case .warmth: return \.warmth
            case .saturation: return \.saturation
            }
        }
        var range: ClosedRange<Double> { self == .exposure ? -2...2 : -100...100 }
        var step: Double { self == .exposure ? 0.05 : 1 }
        func text(_ adjustment: DevelopAdjustments) -> String {
            let value = adjustment[keyPath: key]
            return String(format: self == .exposure ? "%+.2f EV" : "%+.0f", abs(value) < step / 2 ? 0 : value)
        }
    }
}

/// A conservative start point. The image is sampled in display-referred sRGB.
/// Neutral areas inform warmth only when they cover enough of the frame.
struct DevelopAdvice: Sendable {
    let settings: DevelopAdjustments
    let message: String

    init(rgba: [UInt8]) {
        var histogram = [Int](repeating: 0, count: 256)
        var chroma = 0.0, colorBias = 0.0
        var samples = 0, neutrals = 0
        for i in stride(from: 0, to: rgba.count - 3, by: 4) where rgba[i + 3] > 240 {
            let r = Double(rgba[i]), g = Double(rgba[i+1]), b = Double(rgba[i+2])
            let y = (54 * r + 183 * g + 19 * b) / 256
            histogram[Int(y)] += 1
            samples += 1
            let spread = max(r, g, b) - min(r, g, b)
            chroma += spread
            if (60...210).contains(y), spread < 28 {
                neutrals += 1
                colorBias += r - b
            }
        }
        guard samples > 0 else {
            settings = .init()
            message = "可手动微调画面"
            return
        }

        func quantile(_ p: Double) -> Double {
            var total = 0
            for (value, count) in histogram.enumerated() {
                total += count
                if Double(total) >= p * Double(samples) { return Double(value) }
            }
            return 255
        }

        var proposed = DevelopAdjustments()
        let low = quantile(0.03), mid = quantile(0.50), high = quantile(0.98)
        if mid < 100 {
            // Leave headroom when bright areas are already near clipping.
            proposed.exposure = min(high > 235 ? 0 : 0.65, ((112 - mid) / 5).rounded() / 20)
        } else if mid > 155 {
            proposed.exposure = -min(0.5, ((mid - 145) / 6).rounded() / 20)
        }
        if low < 32 && mid < 150 { proposed.shadows = 16 }
        if high > 235 { proposed.highlights = -22 }
        let span = high - low
        if span < 158 && span > 24 && low > 24 && high < 225 { proposed.contrast = 10 }
        if neutrals > samples / 8 {
            let cast = colorBias / Double(neutrals)
            if abs(cast) > 6 { proposed.warmth = max(-24, min(24, -cast.rounded())) }
        }
        let meanChroma = chroma / Double(samples)
        if (8..<42).contains(meanChroma) { proposed.saturation = 8 }
        if meanChroma > 120 { proposed.saturation = -6 }

        settings = proposed
        if proposed.exposure > 0 { message = "中间调偏暗，建议提高曝光" }
        else if proposed.exposure < 0 { message = "中间调偏亮，建议降低曝光" }
        else if proposed.highlights < 0 && proposed.shadows > 0 { message = "明暗反差大，建议压高光、提阴影" }
        else if proposed.highlights < 0 { message = "亮部接近纯白，建议压低高光" }
        else if proposed.shadows > 0 { message = "暗部较深，建议提亮阴影" }
        else if proposed.warmth != 0 { message = proposed.warmth < 0 ? "中性色偏暖，建议调冷" : "中性色偏冷，建议调暖" }
        else if proposed.contrast > 0 { message = "明暗层次较平，建议增加对比" }
        else if proposed.saturation != 0 { message = proposed.saturation > 0 ? "色彩较淡，建议略增饱和度" : "色彩浓烈，建议略降饱和度" }
        else { message = "光色较均衡，建议保留原调" }
    }
}
