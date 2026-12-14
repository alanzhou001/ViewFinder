import Foundation
import Observation

/// Version stamps are local. The sample time is monotonic uptime in seconds,
/// captured with the observation, not when the request reaches the model.
struct PlanningContext: Equatable {
    var taskID: UUID
    var subjectID: String
    var intentVersion: UInt64
    var configurationID: UInt64
    var spaceVersion: UInt64 = 0
    var mode: GuideMode
    var enabled: Bool
    var isRecording: Bool
    var locked: Bool
    var targets: [FramingTarget]
    var sampledAt = ProcessInfo.processInfo.systemUptime

    var eligible: Bool {
        enabled && !isRecording && !locked && mode != .quick && !subjectID.isEmpty
            && targets.count >= 2 && Set(targets).count == targets.count
    }

    func stillMatches(_ current: Self) -> Bool {
        // Motion can reorder the local list. The set, versions and locks matter.
        eligible && current.eligible && taskID == current.taskID && subjectID == current.subjectID
            && intentVersion == current.intentVersion && configurationID == current.configurationID
            && spaceVersion == current.spaceVersion && mode == current.mode
            && Set(targets) == Set(current.targets) && current.sampledAt >= sampledAt
    }
}

@MainActor
@Observable
final class FramingPlanner {
    private struct Request {
        let id = UUID()
        let context: PlanningContext
        let intent: String
        let automatic: Bool
        var deadline: TimeInterval { context.sampledAt + (automatic ? 1.5 : 5) }
    }

    private let ranker: any FramingRanker
    private let now: () -> TimeInterval
    private let hasCapacity: () -> Bool
    @ObservationIgnored private var latest: PlanningContext?
    @ObservationIgnored private var current: Request?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var starts = [TimeInterval]()
    @ObservationIgnored private var automaticTasks = Set<UUID>()
    @ObservationIgnored private var manualTasks = Set<UUID>()
    @ObservationIgnored private var externalOwner: UUID?

    private(set) var suggestion: FramingTarget?
    private(set) var message: String?
    private(set) var isPlanning = false
    private(set) var requestCount = 0

    var isAvailable: Bool { hasCapacity() && ranker.isAvailable }

    // A user-approved comparison shares the same manual request and rolling
    // budget as the on-device planner. It does not require a local model.
    func reserveExternal(taskID: UUID, owner: UUID) -> Bool {
        let time = now()
        starts.removeAll { time - $0 >= 60 }
        guard time.isFinite, externalOwner == nil, worker == nil, !isPlanning, hasCapacity(),
              starts.count < 3, manualTasks.insert(taskID).inserted else { return false }
        starts.append(time)
        externalOwner = owner
        return true
    }

    func releaseExternal(owner: UUID) {
        if externalOwner == owner { externalOwner = nil }
    }

    init(ranker: any FramingRanker = OnDeviceFramingRanker(),
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         hasCapacity: @escaping () -> Bool = {
             let heat = ProcessInfo.processInfo.thermalState
             return heat == .nominal || heat == .fair
         }) {
        self.ranker = ranker
        self.now = now
        self.hasCapacity = hasCapacity
    }

    /// Supply the currently feasible, distinct options on changes. No inference
    /// starts here, including while browsing or refreshing the same scene.
    func update(_ context: PlanningContext) {
        if let current, !current.context.stillMatches(context) || !isAvailable {
            cancel()
        }
        latest = context
    }

    /// Automatic calls are reserved for complex intent before a lock. Explicit
    /// comparisons share the same per-minute budget across Guide and Explore.
    func request(_ context: PlanningContext, intent: String, automatic: Bool = false) {
        update(context)
        guard context.eligible else { cancel(); return }
        let text = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 1024 else {
            cancel()
            message = "请简短描述希望主体在画面中的位置"
            return
        }
        if let current, current.automatic == automatic, current.intent == text { return }
        let request = Request(context: context, intent: text, automatic: automatic)
        cancel()
        latest = context
        guard ready(request) else { return }
        current = request
        isPlanning = true
        let remaining = request.deadline - now()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
            self?.expire(request.id)
        }
        if worker == nil { start(request) }
    }

    /// Invalidate synchronously on shutter, feature disable, backgrounding or
    /// lost tracking. A provider ignoring cancellation still occupies its slot.
    func cancel() {
        worker?.cancel()
        expiry?.cancel()
        expiry = nil
        latest = nil
        current = nil
        isPlanning = false
        suggestion = nil
        message = nil
    }

    private func ready(_ request: Request) -> Bool {
        let time = now()
        guard let latest, request.context.stillMatches(latest) else { return false }
        guard request.context.sampledAt.isFinite, request.context.sampledAt <= time,
              time < request.deadline else {
            message = "构图信息已过期，保留本地方案"
            return false
        }
        guard isAvailable else {
            message = "端侧模型暂不可用，保留本地方案"
            return false
        }
        starts.removeAll { time - $0 >= 60 }
        let id = request.context.taskID
        guard externalOwner == nil, starts.count < 3, !manualTasks.contains(id),
              !request.automatic || !automaticTasks.contains(id) else {
            message = "本轮比较次数已用完，保留本地方案"
            return false
        }
        return true
    }

    private func start(_ request: Request) {
        // 'current' doubles as the single latest pending request while a
        // previous provider is unwinding. Charge only calls actually started.
        worker = Task { [weak self, ranker] in
            guard !Task.isCancelled, self?.begin(request) == true else {
                self?.finish(request, response: nil)
                return
            }
            let result = try? await ranker.choose(intent: request.intent, targets: request.context.targets)
            self?.finish(request, response: result)
        }
    }

    private func begin(_ request: Request) -> Bool {
        guard current?.id == request.id else { return false }
        guard ready(request) else {
            let reason = message
            cancel()
            message = reason
            return false
        }
        if request.automatic { automaticTasks.insert(request.context.taskID) }
        else { manualTasks.insert(request.context.taskID) }
        starts.append(now())
        requestCount += 1
        return true
    }

    private func expire(_ id: UUID) {
        guard current?.id == id else { return }
        cancel()
        message = "构图建议已过期，保留本地方案"
    }

    private func finish(_ request: Request, response: String?) {
        worker = nil
        guard current?.id == request.id else {
            if let current { start(current) }
            return
        }
        isPlanning = false
        guard now() < request.deadline else { expire(request.id); return }
        guard let latest, request.context.stillMatches(latest), isAvailable,
              let response, let candidate = FramingTarget(rawValue: response),
              request.context.targets.contains(candidate), latest.targets.contains(candidate) else {
            cancel()
            message = "未选出合适的构图，保留本地方案"
            return
        }
        // The caller must confirm again before changing a target. No device
        // operations, generated instructions or numeric moves can pass through.
        suggestion = candidate
        message = "端侧建议 · \(candidate.rawValue)"
    }
}
