#if DEBUG
import Foundation

/// E06 offline experiment. The injected mock sees only positional labels and a
/// fixed preference. No image data, free text, device handles or action channel.
@MainActor
final class SceneComparison {
    enum Preference { case preserveRoof, leaveSky, emphasizeDepth }

    struct Candidate: Equatable {
        let id: UUID
        let revision: UInt64
        let sampledAt: TimeInterval // monotonic seconds at observation
    }

    struct Snapshot: Equatable {
        var taskID: UUID
        var sceneVersion: UInt64
        var intentVersion: UInt64
        var configurationID: UInt64
        var rotationAngle: Double
        var zoomFactor: Double
        var mode: GuideMode
        var isPhoto: Bool
        var enabled: Bool
        var locked: Bool
        var preference: Preference
        var candidates: [Candidate] // ordered exactly as reviewed

        func eligible(at time: TimeInterval) -> Bool {
            enabled && isPhoto && !locked && mode == .explore && rotationAngle.isFinite &&
                zoomFactor.isFinite && zoomFactor > 0 && (2...3).contains(candidates.count) &&
                Set(candidates.map(\.id)).count == candidates.count &&
                candidates.allSatisfy { $0.sampledAt >= 0 && $0.sampledAt <= time && time - $0.sampledAt < 5 }
        }
    }

    struct Approval: Equatable { fileprivate let nonce = UUID() }
    struct Reply {
        let finishReason: String
        let content: String?
    }
    typealias MockProvider = @MainActor ([String], Preference) async throws -> [Reply]

    private let provider: MockProvider
    private let now: () -> TimeInterval
    private var current: Snapshot?
    private var approved: Approval?
    private var active: Approval?
    private var worker: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var starts = [TimeInterval]()
    private var attempted = Set<UUID>()
    private var chosen: Candidate?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         provider: @escaping MockProvider) {
        self.provider = provider
        self.now = now
    }

    /// A choice is only a reference for review. It never applies a setting.
    var suggestion: Candidate? { current?.eligible(at: now()) == true ? chosen : nil }
    var isComparing: Bool { active != nil }

    func update(_ snapshot: Snapshot) {
        if current != snapshot || !snapshot.eligible(at: now()) { cancel() }
        current = snapshot
    }

    /// Call only after explicit confirmation of this exact snapshot.
    func authorizeOnce(for reviewed: Snapshot) -> Approval? {
        approved = nil
        guard current == reviewed, worker == nil, reviewed.eligible(at: now()),
              !attempted.contains(reviewed.taskID) else { return nil }
        let token = Approval()
        approved = token
        return token
    }

    func compare(_ token: Approval) {
        guard approved == token else { return }
        approved = nil
        guard let snapshot = current, snapshot.eligible(at: now()), worker == nil else { return }
        active = token
        worker = Task { [weak self, provider] in
            defer { self?.worker = nil }
            guard self?.begin(snapshot, token: token) == true else { return }
            let labels = Array(["A", "B", "C"].prefix(snapshot.candidates.count))
            let replies = try? await provider(labels, snapshot.preference)
            guard let self, active == token else { return }
            timeout?.cancel()
            timeout = nil
            active = nil
            guard current == snapshot, snapshot.eligible(at: now()),
                  let replies, let index = Self.selection(replies, labels: labels) else { return }
            chosen = snapshot.candidates[index]
        }
    }

    /// A late mock that ignores cancellation retains the single worker slot.
    func cancel() {
        worker?.cancel()
        timeout?.cancel()
        timeout = nil
        current = nil
        approved = nil
        active = nil
        chosen = nil
    }

    private func begin(_ snapshot: Snapshot, token: Approval) -> Bool {
        guard active == token else { return false }
        let time = now()
        starts.removeAll { time - $0 >= 60 }
        guard current == snapshot, snapshot.eligible(at: time), starts.count < 3,
              let oldest = snapshot.candidates.map(\.sampledAt).min(),
              attempted.insert(snapshot.taskID).inserted else {
            active = nil
            return false
        }
        starts.append(time)
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5 - (time - oldest))) } catch { return }
            if self?.active == token { self?.cancel() }
        }
        return true
    }

    private static func selection(_ replies: [Reply], labels: [String]) -> Int? {
        guard replies.count == 1, let reply = replies.first, reply.finishReason == "stop",
              let text = reply.content, text.utf8.count <= 256 else { return nil }
        // Accept only this JSON subset. Dictionary decoding could hide duplicate keys.
        let shape = #/[ \t\r\n]*\{[ \t\r\n]*"choice"[ \t\r\n]*:[ \t\r\n]*"(A|B|C|abstain)"[ \t\r\n]*\}[ \t\r\n]*/#
        guard let match = text.wholeMatch(of: shape) else { return nil }
        return labels.firstIndex(of: String(match.1))
    }
}
#endif
