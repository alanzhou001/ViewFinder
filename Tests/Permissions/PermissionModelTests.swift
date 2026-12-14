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
            await model.request(kind)?.value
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
            await model.request(kind)?.value
            XCTAssertEqual(model.status(for: kind), service.states[kind])
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testUnresolvedRequestCanBeRetriedButDenialCannot() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        await model.request(.motion)?.value
        XCTAssertEqual(model.status(for: .motion), .failed)
        XCTAssertNil(model.requesting)
        service.onRequest = { [unowned service] in service.states[$0] = .denied }
        await model.request(.motion)?.value
        await model.request(.motion)?.value
        XCTAssertEqual(model.status(for: .motion), .denied)
        XCTAssertEqual(service.requests, [.motion, .motion])
    }

    func testPendingPromptBlocksDuplicateAndOtherRequests() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        service.onRequest = { [unowned model, unowned service] kind in
            guard service.requests.count == 1 else { return }
            XCTAssertEqual(model.requesting, .camera)
            await model.request(.camera)?.value
            await model.request(.microphone)?.value
            service.states[kind] = .authorized
        }
        await model.request(.camera)?.value
        XCTAssertEqual(service.requests, [.camera])
        XCTAssertEqual(model.status(for: .camera), .authorized)
        XCTAssertNil(model.requesting)
    }

    func testActionQueuedBeforeBackgroundDoesNotStartOrReplayOnReturn() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        let queued = model.request(.motion)
        XCTAssertEqual(model.requesting, .motion)
        model.enterBackground()
        XCTAssertNil(model.request(.camera))
        model.enterForeground()
        await queued?.value
        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertNil(model.requesting)
        await model.request(.camera)?.value
        XCTAssertEqual(service.requests, [.camera])
    }

    func testCancelledTaskCannotClearNewRequestForSamePermission() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        let stale = model.request(.motion)
        model.enterBackground()
        model.enterForeground()
        service.onRequest = { [unowned service, unowned model] kind in
            await stale?.value
            XCTAssertEqual(model.requesting, .motion)
            service.states[kind] = .authorized
        }
        await model.request(.motion)?.value
        XCTAssertEqual(service.requests, [.motion])
        XCTAssertEqual(model.status(for: .motion), .authorized)
        XCTAssertNil(model.requesting)
    }

    func testCancelDiscardsLateResultUntilFreshForegroundRead() async {
        let service = FakePermissions()
        let model = PermissionModel(service: service)
        service.onRequest = { [unowned model, unowned service] kind in
            model.cancelRequest()
            XCTAssertTrue(Task.isCancelled)
            service.states[kind] = .authorized
        }
        await model.request(.motion)?.value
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
        await model.request(.photoLibrary)?.value
        XCTAssertEqual(model.status(for: .photoLibrary), .denied)
        XCTAssertEqual(service.requests, [.photoLibrary])
    }
}
