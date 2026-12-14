import AVFoundation
import CoreMotion
import Observation

struct CropCard: Identifiable {
    let id: FramingTarget
    let image: CGImage
}

@MainActor
@Observable
final class GuideController {
    var enabled = true { didSet { if !enabled { revoke(); planner.cancel(); deepSeek.cancel() } } }
    var mode: GuideMode = .guide { didSet { revoke(); planner.cancel(); deepSeek.cancel() } }
    var histogram = false
    var zebra = false
    var level = false
    var canOfferSettings = true { didSet { if !canOfferSettings { revoke() } } }
    var intent = ""
    let planner = FramingPlanner()
    let calibration = PhotoCalibration()
    @ObservationIgnored private var usingMotion = false
    let deepSeek = DeepSeekComparison()
    private(set) var trackingIssue: String?
    private var outsideSince: TimeInterval?
    private(set) var recoveryCount = 0
    private(set) var clippedCount = 0
    private(set) var localCount = 0

    var trackingReport: String {
        "主体 · 局部特征选中 \(localCount) 次 · 部分可见 \(clippedCount) 帧 · 重获 \(recoveryCount) 次\n最近退出原因 · " + (trackingIssue ?? "暂无")
    }
    let review = ShotReview()
    private(set) var frame: FrameSample?
    private(set) var target = FramingTarget.center
    private(set) var locked = false
    private(set) var cards = [CropCard]()
    private(set) var lost = false
    private(set) var pulse = false
    private(set) var roll: Double?
    private(set) var advice: GuidanceCue?
    private(set) var task = UUID()
    private var subject = ""
    private var choosingInitialTarget = false
    private(set) var intentVersion: UInt64 = 0
    private(set) var version: UInt64 = 0
    private var epoch: UInt64 = 0
    private var timing = TimingGate()
    private var rejected: Set<FramingTarget> = []
    private var previousPulse = -1.0
    private var motion = CMMotionManager()
    @ObservationIgnored private var activeAnalyzer: FrameAnalyzer?
    @ObservationIgnored private var permit: SuggestionPermit?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    enum Correction { case include, exclude }
    var correction: Correction?

    func selection(for point: CGPoint) -> SubjectSelection {
        guard let seed = frame?.observation?.anchor, let correction else { return .tap(point) }
        var positive: [CGPoint] = [], negative: [CGPoint] = []
        if case let .refine(_, include, exclude) = frame?.observation?.prompts {
            positive = include
            negative = exclude
        }
        if correction == .include { positive.append(point) } else { negative.append(point) }
        return .refine(seed: seed, include: positive, exclude: negative)
    }

    func updateViewport(_ state: CameraState) {
        deepSeek.cancel()
        calibration.invalidate()
        clearTiming()
        cards = []
        planner.cancel()
        #if DEBUG
        activeScene = sceneRequest(state)
        activeAnalyzer?.sceneRequest = activeScene
        #endif
    }

    var viewport = CGSize.zero
    private(set) var destination: CGPoint?
    private var selectedAt: TimeInterval?
    var aim: CGPoint { destination ?? CGPoint(x: target.x, y: 0.5) }
    var selecting: Bool { !subject.isEmpty && !tracking }
    var hasSubject: Bool { !subject.isEmpty }
    var targetName: String { destination == nil ? target.rawValue : "自定落点" }

    func setDestination(_ point: CGPoint) {
        guard tracking, !locked, mode != .quick,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) else { return }
        revoke()
        deepSeek.cancel()
        planner.cancel()
        destination = point
        clearTiming()
    }

    func geometryReport(_ state: CameraState) -> String {
        guard state.configurationID == version, let frame, frame.fresh(at: FrameSample.now),
              let map = frame.mapping(viewport: viewport, mirrored: state.lens?.isFront == true) else {
            return "暂无有效分析帧"
        }
        let visible = map.visible
        let region = String(format: "可见区域 · 左 %.1f%% 上 %.1f%% 宽 %.1f%% 高 %.1f%%",
                            visible.minX * 100, visible.minY * 100, visible.width * 100, visible.height * 100)
        guard let data = frame.intrinsics,
              data.isCurrent(state: state, sampleTime: frame.time, size: frame.size, now: FrameSample.now) else {
            return region + "\n本帧无有效内参 · 仅二维取景"
        }
        let p = map.display(data.normalizedPrincipalPoint)
        return region + "\n" + data.report + String(format: "\n预览主点 (%.1f, %.1f) pt", p.x, p.y)
    }

    private var permitsRecovery: Bool {
        #if DEBUG
        allowRecovery
        #else
        false
        #endif
    }

    #if DEBUG
    var allowRecovery = false
    var sceneGoal: SceneGoal?
    var preferSky = false
    private var activeScene: SceneRequest?

    func offersScene(_ state: CameraState) -> Bool {
        enabled && mode != .quick && state.mode == .photo && state.lens?.isFront == false &&
            state.canAnalyze && state.photoDirectionMatchesPreview
    }

    func sceneRequest(_ state: CameraState) -> SceneRequest? {
        guard offersScene(state), let sceneGoal, viewport.width > 0, viewport.height > 0 else { return nil }
        return SceneRequest(goal: sceneGoal, viewport: viewport, configuration: state.configurationID)
    }

    func sceneCue(_ state: CameraState) -> SceneCue? {
        guard !lost, state.isRunning, let activeScene, activeScene == sceneRequest(state),
              let frame, frame.sceneBinding == activeScene, frame.fresh(at: FrameSample.now) else { return nil }
        return frame.landscape
    }
    #endif

    var tracking: Bool { enabled && !subject.isEmpty && frame?.rect != nil }
    var choices: [FramingOption] {
        guard let frame, let rect = frame.rect, enabled,
              let map = frame.mapping(viewport: viewport, mirrored: false) else { return [] }
        return FramingOption.options(for: map.composition(rect), anchor: frame.observation?.anchor.map(map.composition))
            .filter { !rejected.contains($0.target) }
            .map { FramingOption(target: $0.target, crop: map.sourceCrop($0.crop)) }
    }

    func reset(_ camera: CameraController, active: Bool, motionAllowed: Bool, selection: SubjectSelection? = nil, preserve: Bool = false) {
        revoke()
        deepSeek.cancel()
        epoch &+= 1
        let generation = epoch
        let state = camera.state
        let resuming = preserve && enabled && !subject.isEmpty && version == state.configurationID
            && frame?.fresh(at: FrameSample.now) == true
        // Switching monitoring tools must never seed a new tracker at a stale point.
        let prior = resuming && frame?.rect != nil ? activeAnalyzer : nil
        let reference = frame?.reference
        let sampleTime = frame?.time
        let selection = enabled && version == state.configurationID && state.canAnalyze && !state.isZooming
            && frame?.fresh(at: FrameSample.now) == true ? selection : nil
        if prior == nil { activeAnalyzer?.cancelSelection() }
        activeAnalyzer = nil
        #if DEBUG
        if prior == nil { activeScene = nil }
        #endif
        if !active || !enabled || version != state.configurationID || state.mode != .photo || mode == .quick {
            calibration.invalidate()
        }
        version = state.configurationID
        if prior == nil {
            resetSubject()
            choosingInitialTarget = mode != .quick && selection != nil
        } else {
            planner.cancel()
            cards.removeAll()
            timing = TimingGate()
            pulse = false
        }
        if prior == nil { frame = nil }
        advice = nil
        lost = false
        motion.stopDeviceMotionUpdates()
        roll = nil
        expiry?.cancel()
        review.clear()
        camera.setThumbnailHandler(nil)
        guard active, state.isRunning else {
            camera.setFrameHandler(nil)
            return
        }
        let checking = enabled && calibration.enabled && state.mode == .photo && mode != .quick
        usingMotion = motionAllowed && motion.isDeviceMotionAvailable
        if (level || checking) && usingMotion {
            motion.deviceMotionUpdateInterval = checking ? 0.01 : 0.1
            motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, _ in
                guard let self, self.epoch == generation else { return }
                if self.level { self.roll = sample.flatMap { MotionReading.rollDegrees(x: $0.gravity.x, y: $0.gravity.y) } }
                if checking, let sample {
                    let rate = sample.rotationRate, a = sample.userAcceleration
                    self.calibration.addMotion(.sample(time: sample.timestamp, x: rate.x, y: rate.y, z: rate.z,
                                                       acceleration: hypot(hypot(a.x, a.y), a.z),
                                                       rotation: Double(state.rotationAngle)))
                }
            }
        }
        if enabled {
            camera.setThumbnailHandler { [weak self] id, image in
                guard let self, self.epoch == generation, self.enabled else { return }
                self.review.add(id, image: image)
            }
        }
        guard state.canAnalyze, enabled || histogram || zebra else {
            camera.setFrameHandler(nil)
            return
        }
        if selection != nil, prior == nil {
            subject = UUID().uuidString
            selectedAt = sampleTime
        }
        #if DEBUG
        let recovery = allowRecovery
        #else
        let recovery = false
        #endif
        let analyzer = prior ?? FrameAnalyzer(photo: enabled && state.mode == .photo, selection: selection,
                                              reference: reference, sampledAt: sampleTime, allowRecovery: recovery)
        #if DEBUG
        if prior == nil {
            activeScene = sceneRequest(state)
            analyzer.sceneRequest = activeScene
        }
        #endif
        activeAnalyzer = analyzer
        let showCrops = mode == .explore, showZebra = zebra
        camera.setFrameHandler { [weak self, weak camera] sample, configuration in
            guard configuration == state.configurationID, var result = analyzer.analyze(sample, thumbnails: showCrops, zebra: showZebra) else { return }
            result.intrinsics = FrameIntrinsics.read(sample, state: state)
            let observation = result
            DispatchQueue.main.async {
                guard let self, let camera, self.epoch == generation, camera.state.isRunning,
                      camera.state.configurationID == configuration else { return }
                self.receive(observation, state: camera.state)
            }
        }
        expiry = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self, generation == self.epoch else { return }
                self.calibration.expire(at: FrameSample.now)
                if let time = self.selectedAt, !SubjectIdentity.current(time, at: FrameSample.now) {
                    self.trackingIssue = "首次识别超过 200 ms"
                    self.resetSubject()
                    self.lost = true
                }
                if let frame = self.frame, !frame.fresh(at: FrameSample.now) {
                    if !self.subject.isEmpty { self.trackingIssue = "分析帧超时"; self.lost = true; self.resetSubject() }
                    self.revoke()
                    self.calibration.resetTarget()
                    self.frame = nil
                    self.advice = nil
                }
            }
        }
    }

    func revoke() {
        permit?.revoke()
        permit = nil
    }

    private func resetSubject() {
        activeAnalyzer?.cancelSelection()
        revoke()
        planner.cancel()
        deepSeek.cancel()
        outsideSince = nil
        subject = ""
        intent = ""
        task = UUID()
        intentVersion &+= 1
        cards = []
        rejected = []
        target = .center
        selectedAt = nil
        destination = nil
        correction = nil
        choosingInitialTarget = false
        locked = false
        clearTiming()
    }

    private func clearTiming() {
        calibration.resetTarget()
        timing = TimingGate()
        previousPulse = -1
        pulse = false
    }

    private func receive(_ sample: FrameSample, state: CameraState) {
        guard sample.fresh(at: FrameSample.now), sample.time > (frame?.time ?? -1) else { return }
        if let time = selectedAt, !SubjectIdentity.current(time, at: FrameSample.now) {
            trackingIssue = "首次识别超过 200 ms"
            resetSubject()
            lost = true
        }
        let wasRecovering = frame?.observation?.recovering == true
        if sample.lost, !subject.isEmpty {
            trackingIssue = sample.observation?.failureReason ?? "未能确认主体"
            resetSubject()
            lost = true
        }
        // After a gap an old tracker may emit a result. Never let it restore the old subject.
        if sample.rect != nil && subject.isEmpty {
            var clean = sample
            clean.rect = nil
            clean.observation = nil
            frame = clean
        } else { frame = sample }
        defer {
            deepSeek.observe(self, state: state)
            if enabled, mode != .quick, let frame, calibration.enabled {
                calibration.update(frame, state: state, viewport: viewport, task: task, aim: aim,
                                   motionAllowed: usingMotion, tracking: tracking)
            }
        }
        guard enabled else { return }
        let currentAdvice = state.isRecording ? nil : state.advice(for: sample)
        if advice != currentAdvice { revoke() }
        advice = currentAdvice
        guard let rect = frame?.rect, let map = sample.mapping(viewport: viewport, mirrored: false) else {
            clearTiming()
            if !cards.isEmpty { cards = [] }
            if sample.observation?.recovering == true { revoke(); planner.cancel(); deepSeek.cancel() }
            return
        }
        if sample.observation?.partial == true { clippedCount += 1 }
        if selectedAt != nil && sample.observation?.usesLocalFeatures == true { localCount += 1 }
        selectedAt = nil
        let anchor = map.composition(sample.observation?.anchor ?? CGPoint(x: rect.midX, y: rect.midY))
        guard CGRect(x: 0, y: 0, width: 1, height: 1).contains(anchor) else {
            if outsideSince == nil { outsideSince = sample.time }
            if state.mode == .photo, permitsRecovery, sample.time - (outsideSince ?? sample.time) <= 0.8 {
                frame?.rect = nil
                frame?.observation = SubjectObservation(recovering: true)
                cards = []
                clearTiming()
                revoke()
                planner.cancel()
                deepSeek.cancel()
            } else {
                trackingIssue = "锚点移出可见画幅"
                resetSubject()
                lost = true
                frame?.rect = nil
                frame?.observation = nil
            }
            return
        }
        outsideSince = nil
        if wasRecovering { recoveryCount += 1 }
        let candidates = choices
        if choosingInitialTarget {
            choosingInitialTarget = false
            if let best = candidates.first { target = best.target }
        }
        let offset = CGPoint(x: anchor.x - aim.x, y: anchor.y - aim.y)
        if timing.observe(ms: Int(sample.time * 1000), offset: offset) { previousPulse = sample.time }
        pulse = sample.time - previousPulse < 0.16
        if let thumbnail = sample.thumbnail, mode == .explore {
            let w = CGFloat(thumbnail.width), h = CGFloat(thumbnail.height)
            cards = candidates.compactMap { option in
                let crop = option.crop.applying(CGAffineTransform(scaleX: w, y: h)).integral
                guard let image = thumbnail.cropping(to: crop) else { return nil }
                return CropCard(id: option.target, image: image)
            }
        } else if !cards.isEmpty {
            cards.removeAll { card in !candidates.contains { $0.target == card.id } }
        }
        planner.update(context(state))
    }

    private func context(_ state: CameraState) -> PlanningContext {
        PlanningContext(taskID: task, subjectID: subject, intentVersion: intentVersion,
                        configurationID: version, mode: mode, enabled: enabled,
                        isRecording: state.isRecording, locked: locked, targets: choices.map(\.target),
                        sampledAt: frame?.time ?? 0)
    }

    func compare(_ state: CameraState) {
        guard frame?.fresh(at: FrameSample.now) == true, state.configurationID == version else { return }
        planner.request(context(state), intent: intent)
    }

    func changeIntent() {
        deepSeek.cancel()
        planner.cancel()
        intentVersion &+= 1
        task = UUID()
    }

    func toggleLock() {
        guard tracking else { return }
        revoke()
        correction = nil
        deepSeek.cancel()
        locked.toggle()
        planner.cancel()
    }

    func select(_ id: FramingTarget) {
        guard !locked, tracking, !rejected.contains(id) else { return }
        planner.cancel()
        revoke()
        deepSeek.cancel()
        target = id
        destination = nil
        clearTiming()
    }

    func reject(_ id: FramingTarget) {
        guard !locked else { return }
        planner.cancel()
        deepSeek.cancel()
        rejected.insert(id)
        cards.removeAll { $0.id == id }
        if choices.isEmpty { resetSubject(); lost = true; frame = nil; return }
        if id == target, let next = choices.first { select(next.target) }
    }

    func apply(_ cue: GuidanceCue, camera: CameraController) {
        let state = camera.state
        guard enabled, canOfferSettings, !state.hasParameterLock, !state.isRecording, state.isRunning,
              state.configurationID == version, let frame, frame.fresh(at: FrameSample.now),
              cue == state.advice(for: frame) else { return }
        if let adjustment = cue.adjustment {
            revoke()
            let ticket = SuggestionPermit(sampledAt: frame.time)
            permit = ticket
            camera.applySuggestion(adjustment, permit: ticket)
        }
    }
}

extension CameraState {
    func advice(for sample: FrameSample) -> GuidanceCue? {
        let video = mode == .video
        let color = video ? movieProfile?.color : nil
        let shot = ShotContext(isVideo: video, fps: movieProfile?.frameRate ?? 30,
                               iso: iso, shutterSeconds: shutter, aperture: aperture,
                               isManual: isManual, isLog: color == .log || color == .log2,
                               isHDR: color == .hdr, apertureRange: apertureRange,
                               isFront: lens?.isFront == true, ev: ev, isoRange: isoRange,
                               shutterRange: shutterRange, evRange: evRange)
        return GuidanceRules(shot: shot, frameAspect: sample.size.width / sample.size.height,
                             subject: nil, luma: sample.light, motion: nil)
            .cues().first { $0.kind == .exposure || $0.kind == .shutter }
    }
}
