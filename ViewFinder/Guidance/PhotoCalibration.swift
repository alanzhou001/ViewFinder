import AVFoundation
import CoreMotion
import Observation

struct PhotoVerification {
    private(set) var validShots = 0
    private(set) var bound = 0.0
    private(set) var lastShot = -Double.infinity
    private(set) var excursions: [String: Double] = [:]

    mutating func record(_ error: RegistrationError, time: Double) {
        guard time.isFinite, time > lastShot else { return }
        if !error.accepted {
            self = Self()
            lastShot = time
            return
        }
        guard time - lastShot >= 0.5 else { return }
        lastShot = time
        validShots += 1
        bound = max(bound, error.maxX, error.maxY)
    }

    mutating func confirm(_ turn: PhotoTurn, visual: Double) -> Bool {
        guard abs(turn.degrees) >= 1.0, abs(turn.degrees) <= 5, visual.isFinite,
              abs(turn.degrees - visual) < 0.6, turn.degrees * visual > 0 else { return false }
        // A series of tiny oscillations cannot validate one large rotation.
        excursions[turn.direction] = max(excursions[turn.direction] ?? 0, min(abs(turn.degrees), abs(visual)))
        return true
    }

    func allows(_ turn: PhotoTurn) -> Bool {
        validShots >= 2 && abs(turn.degrees) >= 1 && abs(turn.degrees) <= min(16, excursions[turn.direction, default: 0])
    }
}

/// Captured by one writer only. Retains an owned, reduced copy, never a pool
/// buffer. Work begins only on a successfully decoded, orientation-checked copy.
struct CalibrationShot {
    let frame: SubjectImage
    let k: FrameIntrinsics
    let viewport: CGSize
    let size: PhotoSize
    let complete: @MainActor (Int64, RegistrationError?, String) -> Void

    func compare(_ image: CGImage, requestID: Int64, time: Double?) {
        guard let time, time.isFinite, abs(time - k.sampleTime) <= 0.2 else {
            Task { @MainActor in complete(requestID, nil, "请求 \(requestID) · 缺少匹配的成片尺寸或时间戳") }
            return
        }
        let detail = String(format: "请求 %lld · 分析帧至成片 %.1f ms · 预览 %.0f×%.0f pt", requestID,
                            (time - k.sampleTime) * 1000, viewport.width, viewport.height)
        let result: RegistrationError?
        if let before = PhotoRegistration(source: frame),
           let after = PhotoRegistration(image: image, width: before.width, height: before.height) {
            result = RegistrationError(before.matches(in: after))
        } else { result = nil }
        Task { @MainActor in complete(requestID, result, detail) }
    }
}

/// H002 in-session validation, scoped to one active camera configuration.
/// Measurements are diagnostic only. No model, calibration work or I/O runs
/// synchronously in a shutter callback.
@MainActor @Observable
final class PhotoCalibration {
    private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = { FrameSample.now }) { self.now = now }

    #if DEBUG
    func waitForAnalysis() async { await check?.value }
    #endif

    var enabled = false {
        didSet { if oldValue != enabled { invalidate(); history = []; status = enabled ? "等待有效主摄内参" : "未开启" } }
    }
    private(set) var status = "未开启"
    private(set) var turn: PhotoTurn?
    private(set) var aligned = false
    private(set) var feedback = 0
    private(set) var history = [String]()
    private(set) var verification = PhotoVerification()
    private(set) var motionChecks = 0
    private(set) var verifiedMotions = 0
    private(set) var lastMotion = "暂无运动对照"
    @ObservationIgnored private var reference: PhotoRayModel?
    @ObservationIgnored private var config: UInt64?
    @ObservationIgnored private var currentViewport: CGSize = .zero
    @ObservationIgnored private var token = UUID()
    @ObservationIgnored private var subjectToken = UUID()
    @ObservationIgnored private var rates = [PhotoMotion]()
    @ObservationIgnored private var last: Sample?

    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var gate = AlignmentGate()
    @ObservationIgnored private var lastEvidence = -Double.infinity
    @ObservationIgnored private var goal: CGPoint?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var lastOrder = -Double.infinity
    @ObservationIgnored private var latestK: FrameIntrinsics?

    private struct Sample {
        let frame: SubjectImage
        let anchor: CGPoint
    }

    var report: String {
        let rows = history.isEmpty ? ["本次尚无照片配对 · 对准静态细节，保持手机稳定并手动拍照"] : history
        let coverage = verification.excursions.sorted { $0.key < $1.key }.map {
            $0.key + String(format: " %.1f°", $0.value)
        }.joined(separator: " · ")
        return (["自然场景标定助手 · " + status,
                 "同配置照片核对 \(verification.validShots)/2 · 运动核对 \(verifiedMotions)/\(motionChecks)",
                 coverage.isEmpty ? "尚无已核对的转向" : "已核对范围 · " + coverage,
                 lastMotion, "内参属于分析帧。时间差来自成片与分析帧时间戳。"] + rows).joined(separator: "\n")
    }

    func addMotion(_ rate: PhotoMotion) {
        guard enabled, rate.time > (rates.last?.time ?? -1) else { return }
        rates.append(rate)
        if rates.count > 70 { rates.removeFirst(20) }
    }

    func invalidate() {
        resetTarget()
        token = UUID()
        config = nil
        reference = nil
        latestK = nil
        verification = .init()
        lastOrder = -.infinity
        rates = []
        motionChecks = 0
        verifiedMotions = 0
        lastMotion = "暂无运动对照"
        status = enabled ? "等待当前配置的内参" : "未开启"
    }

    func resetTarget() {
        generation = UUID()
        check?.cancel()
        check = nil
        last = nil
        goal = nil
        clearFeedback()
    }

    private func clearFeedback() {
        if aligned || turn != nil { status = "等待新的运动核对" }
        gate = .init()
        aligned = false
        turn = nil
        lastEvidence = -.infinity
    }

    func expire(at now: Double) {
        if now - lastEvidence > 0.2, aligned || turn != nil { clearFeedback() }
    }

    func accepts(_ state: CameraState, frame: FrameSample?, viewport: CGSize) -> Bool {
        guard enabled, config == state.configurationID, viewport == currentViewport,
              let frame, let k = frame.intrinsics, let latestK, latestK.sampleTime == k.sampleTime else { return false }
        return k.isCurrent(state: state, sampleTime: frame.time, size: frame.size, now: now())
    }

    func prepare(_ frame: FrameSample?, state: CameraState, viewport: CGSize) -> CalibrationShot? {
        guard accepts(state, frame: frame, viewport: viewport),
              let size = state.photoSize, let k = frame?.intrinsics, let copy = frame?.reference, copy.time == k.sampleTime else { return nil }
        let id = token
        let version = state.configurationID
        let description = "\(state.lens?.title ?? "后摄") · \(ZoomSource.label(state.displayZoomFactor)) · \(state.photoFormat.title) \(state.photoSize?.id ?? "—") · \(Int(state.rotationAngle))°"
        return CalibrationShot(frame: copy, k: k, viewport: viewport, size: size) { [weak self] _, error, detail in
            guard let self, self.enabled else { return }
            let current = self.token == id && self.config == version && k.sampleTime > self.lastOrder
            let verdict = error?.detail ?? "无法配对"
            let label = current ? verdict : "已过期，仅记录 · " + verdict
            self.history.insert("配置 \(version) · \(description)\n\(detail)\n\(k.report)\n\(label)", at: 0)
            self.history = Array(self.history.prefix(12))
            guard current else { return }
            self.lastOrder = k.sampleTime
            self.verification.record(error ?? RegistrationError([]), time: k.sampleTime)
            self.resetTarget()
        }
    }

    func update(_ frame: FrameSample, state: CameraState, viewport: CGSize, task: UUID, aim: CGPoint,
                motionAllowed: Bool, tracking: Bool) {
        guard enabled else { return }
        guard state.mode == .photo, state.lens?.isFront == false, [.heic, .jpeg].contains(state.photoFormat),
              let k = frame.intrinsics, k.isCurrent(state: state, sampleTime: frame.time, size: frame.size, now: now()),
              let map = frame.mapping(viewport: viewport, mirrored: false),
              abs(map.visible.width - 1) < 0.001, abs(map.visible.height - 1) < 0.001,
              let model = PhotoRayModel(dimensions: k.size, fx: k.fx, fy: k.fy, cx: k.cx, cy: k.cy, visible: map.visible) else {
            if config != nil { invalidate() }
            status = "请使用后摄 HEIC/JPEG，等待有效内参及完整画幅"
            return
        }
        if config != state.configurationID || viewport != currentViewport || reference?.matches(model) != true {
            invalidate()
            config = state.configurationID
            currentViewport = viewport
            reference = model
        }
        latestK = k
        let needed = max(0, 2 - verification.validShots)
        if needed > 0 {
            status = "保持机位，间隔拍 \(needed) 张静态细节核验画幅"
        } else if !motionAllowed {
            status = "画幅已核对 · 请开启运动权限"
        } else if !tracking {
            status = "点选静态细节，再缓慢原地转动手机"
        } else if frame.observation?.partial == true {
            status = "主体部分出画 · 暂停角度核对"
        } else if verification.excursions.isEmpty {
            status = "已核对画幅 · 沿一个方向小幅转动手机"
        }
        guard tracking, motionAllowed, let image = frame.reference, image.time == frame.time, let observation = frame.observation,
              !observation.partial, !observation.recovering, let anchor = observation.anchor,
              map.visible.contains(anchor) else {
            if last != nil || check != nil { resetTarget() }
            return
        }
        if task != subjectToken || aim != goal {
            resetTarget()
            subjectToken = task
            goal = aim
        }
        let next = Sample(frame: image, anchor: map.composition(anchor))
        if let prior = last, frame.time - prior.frame.time > 0.2 { resetTarget(); goal = aim }
        if let previous = last, hypot(previous.anchor.x - next.anchor.x, previous.anchor.y - next.anchor.y) > 0.007 {
            clearFeedback()
            if check != nil { resetTarget(); goal = aim }
        }
        guard check == nil else { return }
        let prior = last
        last = next
        guard let prior, let motion = PhotoMotion.between(rates, from: prior.frame.time, to: frame.time) else {
            clearFeedback()
            return
        }
        validate(prior, next, gyro: motion, model: model)
    }

    private func present(_ sample: Sample, model: PhotoRayModel) {
        let time = sample.frame.time
        guard verification.validShots >= 2, let aim = goal, !verification.excursions.isEmpty,
              let gap = model.angularGap(sample.anchor, to: aim),
              SubjectIdentity.current(time, at: now()) else { clearFeedback(); return }
        lastEvidence = time
        let offset = CGPoint(x: sample.anchor.x - aim.x, y: sample.anchor.y - aim.y)
        let proposed = model.proposal(from: sample.anchor, to: aim, reserve: verification.bound)
        turn = proposed.flatMap { verification.allows($0) ? $0 : nil }
        let pulse = gate.update(ms: Int(time * 1000), degrees: gap, dx: offset.x, dy: offset.y)
        aligned = gate.aligned
        if aligned { turn = nil }
        if pulse { feedback &+= 1 }
        status = turn != nil || aligned ? "当前画幅与运动已核对" : "单轴小幅转动 · 核对所需方向和角度"
    }

    private func validate(_ before: Sample, _ after: Sample, gyro: PhotoTurn, model: PhotoRayModel) {
        let id = generation
        motionChecks += 1
        guard let angle = model.solve(before.anchor, to: after.anchor, horizontal: gyro.horizontal),
              let predicted = model.project(before.anchor, by: gyro),
              hypot(predicted.x - after.anchor.x, predicted.y - after.anchor.y) < 0.012 else {
            clearFeedback()
            lastMotion = "主体局部移动或视差过大"
            return
        }
        check = Task.detached(priority: .userInitiated) { [weak self] in
            let pairs: [PhotoRegistration.Pair]
            if let a = PhotoRegistration(source: before.frame), let b = PhotoRegistration(source: after.frame) {
                pairs = a.matches(in: b, radius: 9)
            } else { pairs = [] }
            guard !Task.isCancelled else { return }
            let valid = Self.agrees(pairs, gyro: gyro, model: model, anchor: before.anchor)
            await self?.finishCheck(id, valid: valid, gyro: gyro, visual: angle.degrees, time: after.frame.time)
        }
    }

    nonisolated static func agrees(_ pairs: [PhotoRegistration.Pair], gyro: PhotoTurn, model: PhotoRayModel,
                                    anchor: CGPoint) -> Bool {
        guard PhotoRegistration.spread(pairs) else { return false }
        var close = false
        for pair in pairs {
            guard let expected = model.project(pair.source, by: gyro),
                  hypot(pair.observed.x - expected.x, pair.observed.y - expected.y) <= 0.013 else { return false }
            if hypot(pair.source.x - anchor.x, pair.source.y - anchor.y) < 0.20 { close = true }
        }
        return close
    }

    private func finishCheck(_ id: UUID, valid: Bool, gyro: PhotoTurn, visual: Double, time: Double) {
        guard generation == id else { return }
        check = nil
        guard valid, let last, let reference, last.frame.time == time,
              SubjectIdentity.current(time, at: now()) else {
            clearFeedback()
            lastMotion = "纹理覆盖不足、视差过大或观测过期"
            return
        }

        if abs(gyro.degrees) >= 1 {
            guard verification.confirm(gyro, visual: visual) else {
                clearFeedback()
                lastMotion = "视觉与惯性方向或角度不符"
                return
            }
            verifiedMotions += 1
            lastMotion = String(format: "%@ · 惯性与视觉角差 %.2f°", gyro.direction, abs(gyro.degrees - visual))
        }
        present(last, model: reference)
    }
}
