import AVFoundation
import CoreMotion
import Photos

extension PermissionModel {
    convenience init() {
        self.init(service: SystemPermissionService())
    }
}

@MainActor
private struct SystemPermissionService: PermissionService {
    func status(for kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .camera: return captureStatus(for: .video)
        case .microphone: return captureStatus(for: .audio)
        case .photoLibrary:
            switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
            case .notDetermined: return .notDetermined
            case .denied: return .denied
            case .restricted: return .restricted
            case .authorized, .limited: return .authorized
            @unknown default: return .failed
            }
        case .motion:
            let status = CMMotionActivityManager.authorizationStatus()
            switch status {
            case .denied: return .denied
            case .restricted: return .restricted
            case .authorized, .notDetermined:
                guard CMMotionActivityManager.isActivityAvailable() else { return .unavailable }
                return status == .authorized ? .authorized : .notDetermined
            @unknown default: return .failed
            }
        }
    }

    private func captureStatus(for mediaType: AVMediaType) -> PermissionStatus {
        let status = AVCaptureDevice.authorizationStatus(for: mediaType)
        switch status {
        case .denied: return .denied
        case .restricted: return .restricted
        case .authorized, .notDetermined:
            guard AVCaptureDevice.default(for: mediaType) != nil else { return .unavailable }
            return status == .authorized ? .authorized : .notDetermined
        @unknown default: return .failed
        }
    }

    func request(_ kind: PermissionKind) async {
        guard status(for: kind) == .notDetermined else { return }
        switch kind {
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .photoLibrary: _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        case .motion:
            // Activity authorization alone says nothing about device attitude or AR tracking.
            let manager = CMMotionActivityManager()
            manager.startActivityUpdates(to: .main) { [weak manager] _ in
                manager?.stopActivityUpdates()
            }
            defer { manager.stopActivityUpdates() }
            // Denial may produce no activity callback. Poll only the permission, never history.
            let deadline = ContinuousClock.now + .seconds(30)
            while CMMotionActivityManager.authorizationStatus() == .notDetermined,
                  ContinuousClock.now < deadline {
                do {
                    try await Task.sleep(for: .milliseconds(200))
                } catch {
                    return
                }
            }
        }
    }
}
