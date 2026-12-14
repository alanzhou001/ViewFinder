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
    @ObservationIgnored private var requestID: UInt64 = 0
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

    // Register the tap synchronously so backgrounding can cancel even an unstarted task.
    @discardableResult
    func request(_ kind: PermissionKind) -> Task<Void, Never>? {
        guard !inBackground, requesting == nil else { return nil }
        let current = service.status(for: kind)
        statuses[kind] = current
        guard current == .notDetermined else { return nil }

        requesting = kind
        requestID += 1
        let task = Task { [weak self, service, requestID] in
            if !Task.isCancelled {
                await service.request(kind)
            }
            // An old system dialog may finish after a new request for the same permission.
            guard let self, self.requestID == requestID else { return }
            self.activeTask = nil
            self.requesting = nil
            guard !Task.isCancelled else { return }
            let result = service.status(for: kind)
            self.statuses[kind] = result == .notDetermined ? .failed : result
        }
        activeTask = task
        return task
    }

    func cancelRequest() {
        activeTask?.cancel()
        activeTask = nil
        requesting = nil
    }
}
