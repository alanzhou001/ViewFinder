import XCTest
@testable import ViewFinder

@MainActor
private final class FakePermissions: PermissionService {
    var states: [PermissionKind: PermissionStatus] = [:]
    var requests: [PermissionKind] = []
    var onRequest: (PermissionKind) async -> Void = { _ in }

    func status(for kind: PermissionKind) -> PermissionStatus {
        states[kind] ?? .notDetermined
    }

    func request(_ kind: PermissionKind) async {
        requests.append(kind)
        await onRequest(kind)
    }
}

@MainActor
final class PermissionModelTests: XCTestCase {
    func testLaunchAndForegroundRefreshNeverPrompt() async {
        let service = FakePermissions()
        service.states = [.camera: .denied, .microphone: .restricted, .motion: .unavailable]
        let model = PermissionModel(service: service)
        XCTAssertEqual(model.status(for: .camera), .denied)
        XCTAssertEqual(model.status(for: .microphone), .restricted)
        XCTAssertEqual(model.status(for: .motion), .unavailable)
        XCTAssertEqual(model.status(for: .photoLibrary), .notDetermined)

        service.states[.camera] = .authorized
        model.refresh()
        XCTAssertEqual(model.status(for: .camera), .authorized)
        service.states[.camera] = .denied
        model.refresh()
        XCTAssertEqual(model.status(for: .camera), .denied)
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testEachActionRequestsOnlyItsOwnPermission() async {
        for kind in PermissionKind.allCases {
            let service = FakePermissions()
            let model = PermissionModel(service: service)
            service.onRequest = { [unowned service] in service.states[$0] = .authorized }
            await model.request(kind)
            XCTAssertEqual(service.requests, [kind])
            XCTAssertEqual(model.status(for: kind), .authorized)
            for other in PermissionKind.allCases where other != kind {
                XCTAssertEqual(model.status(for: other), .notDetermined)
            }
            XCTAssertNil(model.requesting)
        }
    }

    func testRechecksSystemBeforeRequestAndSkipsUnavailableOrDecidedAccess() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        service.states = [
            .camera: .denied, .microphone: .authorized, .motion: .unavailable, .photoLibrary: .restricted
        ]
        for kind in PermissionKind.allCases {
            await model.request(kind)
            XCTAssertEqual(model.status(for: kind), service.states[kind])
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testUnresolvedRequestCanBeRetriedButDenialCannot() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        await model.request(.motion)
        XCTAssertEqual(model.status(for: .motion), .failed)
        XCTAssertNil(model.requesting)
        service.onRequest = { [unowned service] in service.states[$0] = .denied }
        await model.request(.motion)
        await model.request(.motion)
        XCTAssertEqual(model.status(for: .motion), .denied)
        XCTAssertEqual(service.requests, [.motion, .motion])
    }

    func testPendingPromptBlocksDuplicateAndOtherRequests() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        service.onRequest = { [unowned model, unowned service] kind in
            guard service.requests.count == 1 else { return }
            XCTAssertEqual(model.requesting, .camera)
            await model.request(.camera)
            await model.request(.microphone)
            service.states[kind] = .authorized
        }
        await model.request(.camera)
        XCTAssertEqual(service.requests, [.camera])
        XCTAssertEqual(model.status(for: .camera), .authorized)
        XCTAssertNil(model.requesting)
    }

    func testActionQueuedBeforeBackgroundDoesNotStartOrReplayOnReturn() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        let queued = Task { await model.request(.motion) }
        model.enterBackground()
        await queued.value
        model.enterForeground()
        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertNil(model.requesting)
        await model.request(.camera)
        XCTAssertEqual(service.requests, [.camera])
    }

    func testCancelDiscardsLateResultUntilFreshForegroundRead() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        service.onRequest = { [unowned model, unowned service] kind in
            model.cancelRequest()
            XCTAssertTrue(Task.isCancelled)
            service.states[kind] = .authorized
        }
        await model.request(.motion)
        XCTAssertNil(model.requesting)
        XCTAssertEqual(model.status(for: .motion), .notDetermined)
        model.refresh()
        XCTAssertEqual(model.status(for: .motion), .authorized)
        XCTAssertEqual(service.requests, [.motion])
    }

    func testForegroundDecisionSupersedesUnfinishedPrompt() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        service.onRequest = { [unowned model, unowned service] kind in
            service.states[kind] = .denied
            model.refresh()
            XCTAssertNil(model.requesting)
            service.states[kind] = .authorized
        }
        await model.request(.photoLibrary)
        XCTAssertEqual(model.status(for: .photoLibrary), .denied)
        XCTAssertEqual(service.requests, [.photoLibrary])
    }
}
