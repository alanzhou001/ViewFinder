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
    var enabled = true { didSet { if !enabled { revoke(); planner.cancel() } } }
    var mode: GuideMode = .guide { didSet { revoke(); planner.cancel() } }
    var histogram = false
    var zebra = false
    var level = false
    var canOfferSettings = true { didSet { if !canOfferSettings { revoke() } } }
    var intent = ""
    let planner = FramingPlanner()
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
    private var intentVersion: UInt64 = 0
    private var version: UInt64 = 0
    private var epoch: UInt64 = 0
    private var timing = TimingGate()
    private var rejected: Set<FramingTarget> = []
    private var previousPulse = -1.0
    private var motion = CMMotionManager()
    @ObservationIgnored private var activeAnalyzer: FrameAnalyzer?
    @ObservationIgnored private var permit: SuggestionPermit?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    #if DEBUG
    var sceneGoal: SceneGoal?
    var preferSky = false
    var viewport = CGSize.zero
    private var activeScene: SceneRequest?

    func offersScene(_ state: CameraState) -> Bool {
        enabled && mode != .quick && state.mode == .photo && state.lens?.isFront == false &&
            state.canAnalyze && state.photoDirectionMatchesPreview && subject.isEmpty && !lost
    }

    func sceneRequest(_ state: CameraState) -> SceneRequest? {
        guard offersScene(state), let sceneGoal, viewport.width > 0, viewport.height > 0 else { return nil }
        return SceneRequest(goal: sceneGoal, viewport: viewport, configuration: state.configurationID)
    }

    func sceneCue(_ state: CameraState) -> SceneCue? {
        guard state.isRunning, let activeScene, activeScene == sceneRequest(state),
              let frame, frame.fresh(at: FrameSample.now) else { return nil }
        return frame.landscape
    }
    #endif

    var tracking: Bool { enabled && frame?.rect != nil }
    var choices: [FramingOption] {
        guard let rect = frame?.rect, enabled else { return [] }
        return FramingOption.options(for: rect).filter { !rejected.contains($0.target) }
    }

    func reset(_ camera: CameraController, active: Bool, motionAllowed: Bool, seed: CGPoint? = nil, preserve: Bool = false) {
        revoke()
        epoch &+= 1
        let generation = epoch
        let state = camera.state
        let resuming = preserve && enabled && !subject.isEmpty && version == state.configurationID
            && frame?.fresh(at: FrameSample.now) == true
        // Switching monitoring tools must never seed a new tracker at a stale point.
        let prior = resuming && frame?.rect != nil ? activeAnalyzer : nil
        let sampleTime = frame?.time
        activeAnalyzer = nil
        #if DEBUG
        activeScene = nil
        #endif
        version = state.configurationID
        if prior == nil {
            resetSubject()
            choosingInitialTarget = mode != .quick && seed != nil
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
        if level && motionAllowed && motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 0.1
            motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, _ in
                guard let self, self.epoch == generation else { return }
                self.roll = sample.flatMap { MotionReading.rollDegrees(x: $0.gravity.x, y: $0.gravity.y) }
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
        if enabled, seed != nil, prior == nil { subject = UUID().uuidString }
        let analyzer = prior ?? FrameAnalyzer(seed: enabled ? seed : nil, sampledAt: sampleTime)
        #if DEBUG
        if prior == nil {
            activeScene = sceneRequest(state)
            analyzer.sceneRequest = activeScene
        }
        #endif
        activeAnalyzer = analyzer
        let showCrops = mode == .explore, showZebra = zebra
        camera.setFrameHandler { [weak self, weak camera] sample, configuration in
            guard configuration == state.configurationID, let observation = analyzer.analyze(sample, thumbnails: showCrops, zebra: showZebra) else { return }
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
                if let frame = self.frame, !frame.fresh(at: FrameSample.now) {
                    if !self.subject.isEmpty { self.lost = true; self.resetSubject() }
                    self.revoke()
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
        revoke()
        planner.cancel()
        subject = ""
        intent = ""
        task = UUID()
        intentVersion &+= 1
        cards = []
        rejected = []
        target = .center
        locked = false
        timing = TimingGate()
        previousPulse = -1
        pulse = false
    }

    private func receive(_ sample: FrameSample, state: CameraState) {
        guard sample.fresh(at: FrameSample.now), sample.time > (frame?.time ?? -1) else { return }
        if sample.lost, !subject.isEmpty { resetSubject(); lost = true }
        // After a gap an old tracker may emit a result. Never let it restore the old subject.
        if sample.rect != nil && subject.isEmpty {
            frame = FrameSample(time: sample.time, size: sample.size, rect: nil, lost: true,
                                light: sample.light, zebra: sample.zebra, thumbnail: nil)
        } else { frame = sample }
        guard enabled else { return }
        let currentAdvice = state.isRecording ? nil : state.advice(for: sample)
        if advice != currentAdvice { revoke() }
        advice = currentAdvice
        guard let rect = frame?.rect else { return }
        let candidates = choices
        if choosingInitialTarget {
            choosingInitialTarget = false
            if let best = candidates.first { target = best.target }
        }
        let offset = CGPoint(x: rect.midX - target.x, y: rect.midY - 0.5)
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
        planner.cancel()
        intentVersion &+= 1
        task = UUID()
    }

    func toggleLock() {
        guard tracking else { return }
        revoke()
        locked.toggle()
        planner.cancel()
    }

    func select(_ id: FramingTarget) {
        guard !locked, tracking, !rejected.contains(id) else { return }
        planner.cancel()
        revoke()
        target = id
        timing = TimingGate()
        pulse = false
        previousPulse = -1
    }

    func reject(_ id: FramingTarget) {
        guard !locked else { return }
        planner.cancel()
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
