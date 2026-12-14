import Foundation
import Observation

/// A local binding. Only the numeric, quantized candidate list leaves this type.
struct DeepSeekSnapshot: Equatable {
    let task: UUID
    let intent: UInt64
    let configuration: UInt64
    let orientation: CGFloat
    let zoom: Double
    let viewport: CGSize
    let visible: CGRect
    let time: TimeInterval
    let targets: [FramingTarget]
    let candidates: [DeepSeekPayload.Candidate]

    init?(task: UUID, intent: UInt64, configuration: UInt64, orientation: CGFloat, zoom: Double,
          viewport: CGSize, visible: CGRect, time: TimeInterval, subject: CGRect, options: [FramingOption]) {
        guard (2...3).contains(options.count), time.isFinite, time >= 0, orientation.isFinite,
              zoom.isFinite, zoom > 0, viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0, !visible.isEmpty, !subject.isEmpty,
              CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -1e-8, dy: -1e-8).contains(visible),
              visible.insetBy(dx: -1e-8, dy: -1e-8).contains(subject) else { return nil }
        var candidates = [DeepSeekPayload.Candidate]()
        let ordered = options.sorted { $0.target.x < $1.target.x }
        for (option, label) in zip(ordered, ["A", "B", "C"]) {
            let crop = option.crop
            guard !crop.isEmpty, crop.contains(subject),
                  visible.insetBy(dx: -1e-8, dy: -1e-8).contains(crop) else { return nil }
            func percentage(_ value: CGFloat) -> Int { Int((100 * min(1, max(0, value))).rounded()) }
            candidates.append(.init(
                id: label, anchorX: percentage(option.target.x),
                left: percentage((subject.minX - crop.minX) / crop.width),
                right: percentage((crop.maxX - subject.maxX) / crop.width),
                top: percentage((subject.minY - crop.minY) / crop.height),
                bottom: percentage((crop.maxY - subject.maxY) / crop.height),
                areaKept: percentage((crop.width / visible.width) * (crop.height / visible.height))
            ))
        }
        guard DeepSeekPayload(preference: .balance, candidates: candidates).valid else { return nil }
        self.task = task
        self.intent = intent
        self.configuration = configuration
        self.orientation = orientation
        self.zoom = zoom
        self.viewport = viewport
        self.visible = visible
        self.time = time
        self.targets = ordered.map(\.target)
        self.candidates = candidates
    }

    @MainActor static func live(_ guide: GuideController, state: CameraState) -> Self? {
        guard guide.enabled, guide.mode == .explore, guide.tracking, !guide.lost, !guide.locked,
              state.mode == .photo, state.isRunning, !state.isBusy, !state.isZooming,
              !state.isRecording, !state.photoInFlight, state.canAnalyze,
              state.photoDirectionMatchesPreview, state.configurationID == guide.version,
              let frame = guide.frame, !frame.lost, frame.fresh(at: FrameSample.now),
              frame.observation?.recovering == false, frame.observation?.partial == false, let subject = frame.rect,
              let map = frame.mapping(viewport: guide.viewport, mirrored: false) else { return nil }
        let options = guide.choices
        guard Set(guide.cards.map(\.id)) == Set(options.map(\.target)) else { return nil }
        return Self(task: guide.task, intent: guide.intentVersion, configuration: state.configurationID,
                    orientation: state.rotationAngle, zoom: state.zoomFactor, viewport: guide.viewport,
                    visible: map.visible, time: frame.time, subject: subject, options: options)
    }

    /// Bind the approved numbers exactly. Only tolerate small tracking jitter
    /// when confirming that the same crop options are still feasible.
    func matches(_ latest: Self?, now: TimeInterval) -> Bool {
        guard let latest, latest.task == task, latest.intent == intent, latest.configuration == configuration,
              latest.orientation == orientation, latest.zoom == zoom, latest.viewport == viewport,
              latest.visible == visible, latest.targets == targets, latest.time >= time, latest.time <= now,
              now - latest.time <= 0.2, now - time < 5 else { return false }
        return zip(candidates, latest.candidates).allSatisfy { a, b in
            abs(a.left - b.left) <= 3 && abs(a.right - b.right) <= 3 &&
            abs(a.top - b.top) <= 3 && abs(a.bottom - b.bottom) <= 3 && abs(a.areaKept - b.areaKept) <= 3
        }
    }
}

@MainActor @Observable
final class DeepSeekComparison {
    typealias Provider = (DeepSeekPayload, String) async throws -> Int?
    private let provider: Provider
    private let now: () -> TimeInterval
    private(set) var reviewing = false
    private(set) var review: DeepSeekSnapshot?
    private(set) var message: String?
    private(set) var isComparing = false
    private var chosen: FramingTarget?
    private var bound: DeepSeekSnapshot?
    @ObservationIgnored private var current: DeepSeekSnapshot?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var token: UUID?

    init(now: @escaping () -> TimeInterval = { FrameSample.now },
         provider: @escaping Provider = { try await DeepSeekClient.compare($0, key: $1) }) {
        self.now = now
        self.provider = provider
    }

    var suggestion: FramingTarget? {
        bound?.matches(current, now: now()) == true ? chosen : nil
    }

    func observe(_ guide: GuideController, state: CameraState) {
        guard reviewing || bound != nil else { return }
        update(DeepSeekSnapshot.live(guide, state: state))
    }

    func update(_ snapshot: DeepSeekSnapshot?) {
        current = snapshot
        if let review, !review.matches(snapshot, now: now()) { self.review = nil }
        if let bound, !bound.matches(snapshot, now: now()) { cancel() }
    }

    func present(_ snapshot: DeepSeekSnapshot?) {
        guard worker == nil, !isComparing else { return }
        cancel()
        reviewing = true
        current = snapshot
        refresh()
    }

    func refresh() {
        guard reviewing, let current, current.matches(current, now: now()) else { review = nil; return }
        review = current
    }

    /// The button carries the exact snapshot shown in the confirmation sheet.
    /// No permission is cached for a later request.
    func confirm(_ snapshot: DeepSeekSnapshot, preference: DeepSeekPayload.Preference,
                 key: String, planner: FramingPlanner) {
        guard reviewing, review == snapshot, worker == nil, DeepSeekClient.acceptsKey(key),
              snapshot.matches(current, now: now()) else { return }
        reviewing = false
        review = nil
        let id = UUID()
        let packet = DeepSeekPayload(preference: preference, candidates: snapshot.candidates)
        bound = snapshot
        token = id
        isComparing = true
        expiry = Task { [weak self] in
            guard let delay = self.map({ 5 - ($0.now() - snapshot.time) }) else { return }
            do { try await Task.sleep(for: .seconds(max(0, delay))) } catch { return }
            guard let self, token == id else { return }
            let pending = isComparing
            cancel()
            if pending { message = "DeepSeek 已超时，保留本机方案" }
        }
        worker = Task { [weak self, provider] in
            defer { self?.worker = nil }
            guard self?.token == id, self?.valid(snapshot) == true else { self?.cancel(); return }
            guard planner.reserveExternal(taskID: snapshot.task, owner: id) else {
                self?.cancel()
                self?.message = "本轮已比较、请求频繁或设备繁忙"
                return
            }
            defer { planner.releaseExternal(owner: id) }
            do {
                let index = try await provider(packet, key)
                guard let self, token == id, valid(snapshot) else { self?.cancel(); return }
                guard let index, snapshot.targets.indices.contains(index) else {
                    cancel()
                    message = "DeepSeek 未选出候选"
                    return
                }
                chosen = snapshot.targets[index]
                isComparing = false
            } catch {
                guard let self, token == id else { return }
                cancel()
                message = (error as? DeepSeekClient.Failure)?.message ?? "连接失败，保留本机方案"
            }
        }
    }

    private func valid(_ snapshot: DeepSeekSnapshot) -> Bool {
        snapshot.matches(current, now: now())
    }

    func cancel() {
        worker?.cancel()
        expiry?.cancel()
        expiry = nil
        token = nil
        current = nil
        chosen = nil
        bound = nil
        message = nil
        review = nil
        reviewing = false
        isComparing = false
        // A cancelled provider must relinquish the existing worker and planner
        // slot itself, even if it ignores Task cancellation.
    }
}
