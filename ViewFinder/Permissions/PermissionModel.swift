import Observation

enum PermissionKind: String, CaseIterable, Identifiable {
    case camera, microphone, photoLibrary, motion

    var id: Self { self }
}

enum PermissionStatus: Equatable {
    case notDetermined, authorized, denied, restricted, unavailable, failed
}

@MainActor
protocol PermissionService {
    func status(for kind: PermissionKind) -> PermissionStatus
    func request(_ kind: PermissionKind) async
}

@MainActor
@Observable
final class PermissionModel {
    private let service: any PermissionService
    private var statuses: [PermissionKind: PermissionStatus] = [:]
    private(set) var requesting: PermissionKind?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var inBackground = false

    init(service: any PermissionService) {
        self.service = service
        refresh()
    }

    func status(for kind: PermissionKind) -> PermissionStatus {
        statuses[kind] ?? .failed
    }

    func refresh() {
        for kind in PermissionKind.allCases {
            statuses[kind] = service.status(for: kind)
        }
        if let requesting, status(for: requesting) != .notDetermined {
            cancelRequest()
        }
    }

    func enterBackground() {
        inBackground = true
        cancelRequest()
    }

    func enterForeground() {
        inBackground = false
        refresh()
    }

    func request(_ kind: PermissionKind) async {
        guard !inBackground, requesting == nil, !Task.isCancelled else { return }
        let current = service.status(for: kind)
        statuses[kind] = current
        guard current == .notDetermined else { return }

        requesting = kind
        let task = Task { [service] in
            guard !Task.isCancelled else { return }
            await service.request(kind)
        }
        activeTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        // System prompts can outlive the screen and even a subsequent request.
        guard activeTask == task else { return }
        activeTask = nil
        requesting = nil
        guard !task.isCancelled, !Task.isCancelled else { return }

        let result = service.status(for: kind)
        statuses[kind] = result == .notDetermined ? .failed : result
    }

    func cancelRequest() {
        activeTask?.cancel()
        activeTask = nil
        requesting = nil
    }
}
