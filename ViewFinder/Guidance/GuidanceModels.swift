import CoreGraphics
import Foundation

/// Supply the current device readings in seconds and f-numbers. A zero reading means unknown.
struct ShotContext: Equatable {
    var isVideo = false
    var fps: Double = 30
    var iso: Double = 0
    var shutterSeconds: Double = 0
    var aperture: Double = 0
    var isManual = false
    var isLog = false
    var isHDR = false
    var previewAspect: Double = 0
    var apertureRange: ClosedRange<Double>?
    var isFront = false
    var ev: Double = 0
    var isoRange: ClosedRange<Double>?
    var shutterRange: ClosedRange<Double>?
    var evRange: ClosedRange<Double>?
}

/// Absolute values, only to be applied after confirmation and a fresh device capability check.
enum GuidanceAdjustment: Equatable {
    case ev(Double)
    case exposure(iso: Double, shutter: Double)
    case aperture(Double)
}

struct GuidanceCue: Equatable, Identifiable {
    enum Kind: String {
        case exposure = "曝光"
        case composition = "构图"
        case movement = "运镜"
        case shutter = "快门"
        case aperture = "光圈"
    }
    let kind: Kind
    let title: String
    let detail: String
    var adjustment: GuidanceAdjustment?
    var id: Kind { kind }
}

struct GuidanceReport: Equatable {
    /// Normalized, top-left origin, in the oriented, mirrored source frame before UI cropping.
    var subject: CGRect?
    var frameAspect: CGFloat = 3.0 / 4.0
    /// 48 luminance bins from black to white, scaled to [0,1] relative to the peak.
    var histogram: [Double] = []
    /// Signed camera tilt in degrees against the nearest horizontal or vertical axis.
    var rollDegrees: Double?
    var cues: [GuidanceCue] = []
    var primary: GuidanceCue? { cues.first }
}
