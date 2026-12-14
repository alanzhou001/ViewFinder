import CoreGraphics
import Foundation

enum GuideMode: String, CaseIterable, Identifiable {
    case quick = "快拍", guide = "引导", explore = "探索"
    var id: Self { self }
}

enum FramingTarget: String, CaseIterable, Identifiable, Codable {
    case left = "左三分", center = "居中", right = "右三分"
    var id: Self { self }
    var x: CGFloat {
        switch self {
        case .left: 1 / 3
        case .center: 0.5
        case .right: 2 / 3
        }
    }
}

/// Unmirrored, upright analysis frame to an aspect-filled preview. Not lens calibration.
struct PreviewMapping {
    let drawn: CGRect
    let mirrored: Bool
    let viewport: CGSize
    /// Normalized region shown by resizeAspectFill, before preview mirroring.
    let visible: CGRect

    init?(source: CGSize, viewport: CGSize, mirrored: Bool, aperture: CGRect? = nil) {
        let full = CGRect(origin: .zero, size: source)
        let clean = aperture ?? full
        guard [source.width, source.height, viewport.width, viewport.height,
               clean.size.width, clean.size.height].allSatisfy({ $0 > 0 && $0.isFinite }),
              full.contains(clean) else { return nil }
        let scale = max(viewport.width / clean.width, viewport.height / clean.height)
        let w = source.width * scale, h = source.height * scale
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        let x = clean.midX * scale - viewport.width / 2
        let y = clean.midY * scale - viewport.height / 2
        visible = CGRect(x: x / w, y: y / h, width: viewport.width / w, height: viewport.height / h)
        drawn = CGRect(x: mirrored ? viewport.width + x - w : -x, y: -y, width: w, height: h)
        self.viewport = viewport
        self.mirrored = mirrored
    }

    func display(_ point: CGPoint) -> CGPoint {
        CGPoint(x: drawn.minX + (mirrored ? 1 - point.x : point.x) * drawn.width,
                y: drawn.minY + point.y * drawn.height)
    }

    func displayTarget(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (mirrored ? 1 - point.x : point.x) * viewport.width, y: point.y * viewport.height)
    }

    func source(_ point: CGPoint) -> CGPoint? {
        guard CGRect(origin: .zero, size: viewport).contains(point) else { return nil }
        let x = (point.x - drawn.minX) / drawn.width
        return CGPoint(x: mirrored ? 1 - x : x, y: (point.y - drawn.minY) / drawn.height)
    }

    func composition(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - visible.minX) / visible.width, y: (point.y - visible.minY) / visible.height)
    }

    func composition(_ box: CGRect) -> CGRect {
        CGRect(origin: composition(box.origin), size: .init(width: box.width / visible.width,
                                                           height: box.height / visible.height))
    }

    func sourceCrop(_ box: CGRect) -> CGRect {
        CGRect(x: visible.minX + box.minX * visible.width, y: visible.minY + box.minY * visible.height,
               width: box.width * visible.width, height: box.height * visible.height)
    }

    func display(_ rect: CGRect) -> CGRect {
        let center = display(CGPoint(x: rect.midX, y: rect.midY))
        let w = rect.width * drawn.width, h = rect.height * drawn.height
        return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    }
}

/// Crops are examples from one observed frame. They never crop the saved photo.
struct FramingOption: Identifiable, Equatable {
    let target: FramingTarget
    let crop: CGRect
    var id: FramingTarget { target }

    static func options(for subject: CGRect, anchor: CGPoint? = nil) -> [Self] {
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard !subject.isEmpty, frame.contains(subject), anchor.map(subject.contains) ?? true else { return [] }
        return FramingTarget.allCases.compactMap { target in
            let x = anchor?.x ?? subject.midX, y = anchor?.y ?? subject.midY
            let width = min(0.8, x / target.x, (1 - x) / (1 - target.x), 2 * y, 2 * (1 - y))
            guard width >= 0.35 else { return nil }
            let crop = CGRect(x: x - target.x * width, y: y - width / 2, width: width, height: width)
            guard frame.insetBy(dx: -1e-8, dy: -1e-8).contains(crop), crop.contains(subject) else { return nil }
            return Self(target: target, crop: crop)
        }.sorted { abs($0.target.x - (anchor?.x ?? subject.midX)) < abs($1.target.x - (anchor?.x ?? subject.midX)) }
    }
}

/// Calibrated angular inputs are intentionally absent from the current live preview.
struct AlignmentGate {
    private(set) var aligned = false
    private var since: Int?
    private var previous: Int?

    mutating func update(ms: Int, degrees: Double?, dx: Double, dy: Double) -> Bool {
        guard let degrees, degrees.isFinite, dx.isFinite, dy.isFinite else {
            self = .init()
            return false
        }
        if let previous {
            if ms <= previous { return false }
            if ms - previous > 200 { self = .init() }
        }
        previous = ms
        let linear = max(abs(dx), abs(dy))
        if aligned {
            if abs(degrees) > 3 || linear > 0.08 { aligned = false; since = nil }
            return false
        }
        guard abs(degrees) <= 2, linear <= 0.05 else { since = nil; return false }
        if since == nil { since = ms }
        aligned = ms - (since ?? ms) >= 400
        return aligned
    }
}

struct TimingGate {
    private var inside = false
    private var previous: Int?
    mutating func observe(ms: Int, offset: CGPoint?) -> Bool {
        guard let offset, offset.x.isFinite, offset.y.isFinite else { self = .init(); return false }
        if let previous {
            guard ms > previous else { return false }
            if ms - previous > 200 { inside = false }
        }
        previous = ms
        let radius = max(abs(offset.x), abs(offset.y))
        if inside {
            if radius > 0.08 { inside = false }
            return false
        }
        inside = radius <= 0.05
        return inside
    }
}
