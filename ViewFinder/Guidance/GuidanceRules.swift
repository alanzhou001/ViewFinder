import CoreGraphics
import Foundation

struct Subject {
    var rect: CGRect
    var faces: Int
}

struct MotionReading {
    var roll: Double?
    var speed: Double = 0
    var panSpeed: Double = 0

    /// Positive means clockwise. Near a flat lay there is no well-defined horizon.
    static func rollDegrees(x: Double, y: Double) -> Double? {
        guard hypot(x, y) > 0.28 else { return nil }
        return (atan2(x, -y) * 180 / .pi).remainder(dividingBy: 90)
    }
}

/// Code levels in the analysis stream, never a claim about sensor or DNG saturation.
struct LumaMetrics {
    var histogram: [Double]
    var average: Double
    var nearWhite: Double
    var nearBlack: Double
    var faceAverage: Double?
}

struct GuidanceRules {
    let shot: ShotContext
    let frameAspect: Double
    let subject: Subject?
    let luma: LumaMetrics?
    let motion: MotionReading?

    private typealias Ranked = (score: Int, cue: GuidanceCue)

    func cues() -> [GuidanceCue] {
        let suggestions = [exposure(), composition(), shutter(), movement(), aperture()]
        return suggestions.compactMap { $0 }.sorted { $0.score > $1.score }.map { $0.cue }
    }

    // Keep a single action modest. Avoid changing both exposure and motion blur when the aim is brightness.
    private func brightnessChange(stops: Double) -> GuidanceAdjustment? {
        if shot.isManual {
            return manualExposure(iso: shot.iso * exp2(stops), shutter: shot.shutterSeconds)
        }
        let target = ((shot.ev + stops) * 10).rounded() / 10
        guard shot.evRange?.contains(target) == true else { return nil }
        return .ev(target)
    }

    private func manualExposure(iso: Double, shutter: Double) -> GuidanceAdjustment? {
        guard shot.isoRange?.contains(iso) == true,
              shot.shutterRange?.contains(shutter) == true,
              iso > 0, shutter > 0 else { return nil }
        return .exposure(iso: iso, shutter: shutter)
    }

    private func exposure() -> Ranked? {
        guard let light = luma else { return nil }
        let extended = shot.isLog || shot.isHDR
        if light.nearWhite > 0.035 {
            if light.nearBlack > 0.12 || (!extended && (light.faceAverage ?? 1) < 0.30) {
                return (99, .init(kind: .exposure, title: "明暗反差大，给主体补光",
                                  detail: "试着换个角度避开亮背景，或用反光板提亮主体，保留两端细节。"))
            }
            let advice = shot.isManual ? "试着降低 ISO，观察直方图右端。" : "试着下调 0.3 EV，再看高光纹理。"
            return (94, .init(kind: .exposure, title: "预览高光接近上限",
                              detail: extended ? "检查最亮区域是否保留纹理。直方图反映预览信号，不能直接判断原片过曝。" : advice,
                              adjustment: extended ? nil : brightnessChange(stops: -0.3)))
        }
        if extended {
            return (8, .init(kind: .exposure, title: "关注高光纹理",
                             detail: "直方图显示预览信号。请按所选曲线检查亮部，避免单凭画面灰度增加曝光。"))
        }
        let darkFace = (light.faceAverage ?? 1) < 0.23
        if darkFace && light.nearWhite > 0.005 {
            return (91, .init(kind: .exposure, title: "面部较暗，试试侧向补光",
                              detail: "背景已经很亮，先给脸部补光或转向光源，减少亮部细节损失。"))
        }
        if darkFace || (light.average < 0.19 && light.nearWhite < 0.005) {
            let advice = shot.isManual ? "优先补光，需要时略微提高 ISO。" : "若想保留暗部细节，可加 0.3 EV 或补光。"
            return (81, .init(kind: .exposure, title: darkFace ? "留意面部亮度" : "画面偏暗",
                              detail: advice, adjustment: brightnessChange(stops: 0.3)))
        }
        if shot.iso >= 800 {
            return (44, .init(kind: .exposure, title: "增加光线，降低噪点",
                              detail: "当前 ISO 较高。试着让主体靠近柔和光源，降低 ISO 后重新检查亮度。"))
        }
        return (14, .init(kind: .exposure, title: "观察主体明暗",
                          detail: "直方图反映整幅预览的亮度分布，拍摄前再检查主体的亮部和暗部细节。"))
    }

    private func shutter() -> Ranked? {
        guard shot.shutterSeconds > 0 else { return nil }
        if shot.isVideo, shot.fps.isFinite, (1...1000).contains(shot.fps) {
            let target = 1 / (2 * shot.fps)
            let denominator = Int((shot.fps * 2).rounded())
            let ratio = shot.shutterSeconds / target
            if (0.76...1.30).contains(ratio) {
                return (12, .init(kind: .shutter, title: "快门接近 180°",
                                  detail: "当前快门适合自然的运动拖影，快速动作可试更短的曝光时间。"))
            }
            let adjusted = manualExposure(iso: shot.iso * ratio, shutter: target)
            let more = adjusted != nil ? "按当前测光同步调整 ISO，切换为手动曝光。" :
                (ratio < 1 ? "亮光下可用减光镜控制进光量。" : "缩短曝光时可适当补光。")
            return (58, .init(kind: .shutter, title: "自然运镜可试 1/\(denominator) 秒",
                              detail: "以 180° 快门为起点。\(more)", adjustment: adjusted))
        }
        if !shot.isVideo, shot.shutterSeconds > 1.0 / 60, (motion?.speed ?? 0) > 2.5 {
            let target = 1.0 / 60
            let choice = manualExposure(iso: shot.iso * shot.shutterSeconds / target, shutter: target)
            return (86, .init(kind: .shutter, title: "稳住机身或试 1/60 秒",
                              detail: "当前快门偏慢，手持可能模糊。加快快门时需要提高 ISO 或增加光线。",
                              adjustment: choice))
        }
        return (10, .init(kind: .shutter, title: "按动作选择快门",
                          detail: "人物走动时可从 1/250 秒开始。静物可借助支撑，延长曝光并降低 ISO。"))
    }

    private func movement() -> Ranked? {
        guard let motion else { return nil }
        if shot.isVideo && motion.speed > 32 {
            let pan = motion.panSpeed > motion.speed * 0.72
            return (89, .init(kind: .movement, title: pan ? "放慢横摇速度" : "减缓镜头移动",
                              detail: "收紧手肘，用身体带动手机，缓慢起步、匀速移动，在终点稍作停留。"))
        }
        if let roll = motion.roll, abs(roll) > 3, abs(roll) < 25 {
            let degrees = Int(abs(roll).rounded())
            return (67, .init(kind: .movement, title: "向\(roll > 0 ? "左" : "右")转正约 \(degrees)°",
                              detail: "若要保持水平，旋转手机让水平线对齐。刻意的斜构图可以保留。"))
        }
        if shot.isVideo {
            return (26, .init(kind: .movement, title: motion.speed > 3 ? "保持匀速，平缓收尾" : "起幅先停留一秒",
                              detail: "先选好落幅，再转动身体带动镜头，结束时留出剪辑余量。"))
        }
        return (11, .init(kind: .movement, title: "按下快门时稳住手机",
                          detail: "手肘靠近身体，轻触快门后稍等片刻再移动。"))
    }

    private func aperture() -> Ranked? {
        guard shot.aperture.isFinite, shot.aperture > 0 else { return nil }
        let f = String(format: "ƒ/%.1f", shot.aperture)
        guard let range = shot.apertureRange, range.upperBound > range.lowerBound else {
            return (9, .init(kind: .aperture, title: "当前光圈 \(f)",
                             detail: "想突出主体，可以适当靠近拍摄，并拉开主体与背景的距离。"))
        }
        let group = (subject?.faces ?? 0) > 1
        let target = group ? min(range.upperBound, shot.aperture * sqrt(2)) : max(range.lowerBound, shot.aperture / sqrt(2))
        let possible = abs(target - shot.aperture) > 0.05
        let detail = group ? "合照可适当收小光圈以增加景深，留意进光量变化。" : "开大光圈可以增加进光量，也会缩小景深。调整后重新检查曝光。"
        return (group && possible ? 53 : 15, .init(kind: .aperture, title: "当前光圈 \(f)", detail: detail,
                                                   adjustment: possible ? .aperture(target) : nil))
    }

    private func composition() -> Ranked? {
        guard let subject else {
            return (19, .init(kind: .composition, title: "确定主体，留意画面边缘",
                              detail: "尝试让视线落在一处，再检查四角有无干扰元素。"))
        }
        let visible = Self.visibleRect(frame: frameAspect, preview: shot.previewAspect)
        let box = subject.rect
        let x = (box.midX - visible.minX) / visible.width
        let y = (box.midY - visible.minY) / visible.height
        guard visible.intersects(box) else { return nil }
        let face = subject.faces > 0
        if face && box.minY < visible.minY + visible.height * 0.04 {
            return (83, .init(kind: .composition, title: "镜头稍向上，留出头顶空间",
                              detail: "让人物的头部离开画面上沿，给视线留一点空间。"))
        }
        if box.width > visible.width * 0.78 || box.height > visible.height * 0.78 {
            return (21, .init(kind: .composition, title: "留意主体边缘",
                              detail: "主体占比较大，稍退一步检查边缘是否完整，也可以保留刻意的特写。"))
        }
        if abs(x - 0.5) > 0.28 {
            let left = (x < 0.5) != shot.isFront
            return (74, .init(kind: .composition, title: "镜头稍向\(left ? "左" : "右")移",
                              detail: "主体靠近边缘，试着把它放到最近的竖向三分线上。"))
        }
        if face && y > 0.54 {
            return (64, .init(kind: .composition, title: "镜头略向下，减少头顶留白",
                              detail: "试着让眼睛落在上方三分线附近，再检查下沿裁切。"))
        }
        if abs(x - 0.5) < 0.06 {
            return (24, .init(kind: .composition, title: "主体居中，检查两侧平衡",
                              detail: "对称场景适合居中构图。若人物看向一侧，可在视线方向多留些空间。"))
        }
        return (23, .init(kind: .composition, title: "主体接近三分线",
                          detail: "检查背景是否与主体重叠，轻微改变机位可以分离轮廓。"))
    }

    static func visibleRect(frame: Double, preview: Double) -> CGRect {
        guard frame > 0, preview > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let w = min(1, preview / frame), h = min(1, frame / preview)
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }
}
