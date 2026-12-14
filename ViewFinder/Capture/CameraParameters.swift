import AVFoundation

/// One user confirmation. Revocation runs synchronously, without waiting for the camera queue.
final class SuggestionPermit: @unchecked Sendable {
    private enum Phase { case available, queued, spent }
    private let lock = NSLock()
    private var phase = Phase.available
    private let sampledAt: TimeInterval

    init(sampledAt: TimeInterval) { self.sampledAt = sampledAt }

    private func fresh(_ now: TimeInterval) -> Bool {
        sampledAt.isFinite && sampledAt >= 0 && now.isFinite && now >= sampledAt && now - sampledAt <= 0.2
    }

    func revoke() { lock.withLock { phase = .spent } }

    func claim(at now: TimeInterval = FrameSample.now) -> Bool {
        lock.withLock {
            guard phase == .available else { return false }
            phase = fresh(now) ? .queued : .spent
            return phase == .queued
        }
    }

    func isCurrent(at now: TimeInterval = FrameSample.now) -> Bool {
        lock.withLock { phase == .queued && fresh(now) }
    }

    // Keep all preparation outside this critical section. Only the final setter and
    // revocation race for the lock, so no queued write can follow a completed revoke().
    func commit(now: () -> TimeInterval = { FrameSample.now }, _ write: () -> Void) -> Bool {
        lock.withLock {
            guard phase == .queued else { return false }
            phase = .spent
            guard fresh(now()) else { return false }
            write()
            return true
        }
    }
}

enum CameraParameter {
    case exposure(Double, Double)
    case aperture(Double)
    case bias(Double)
    case focus(Double?)
    case whiteBalance(Double?)
    case reset
}

extension CameraEngine {
    func readParameters(_ device: AVCaptureDevice) {
        let format = device.activeFormat
        state.iso = Double(device.iso)
        state.shutter = device.exposureDuration.seconds
        state.aperture = Double(device.lensAperture)
        state.ev = Double(device.exposureTargetBias)
        state.focusPosition = Double(device.lensPosition)
        let gains = device.deviceWhiteBalanceGains
        if [gains.redGain, gains.greenGain, gains.blueGain].allSatisfy({ $0 >= 1 && $0 <= device.maxWhiteBalanceGain }) {
            state.whiteBalanceTemperature = Double(device.temperatureAndTintValues(for: gains).temperature)
        } else { state.whiteBalanceTemperature = 0 }
        state.exposureLocked = device.exposureMode == .custom || device.exposureMode == .locked
        state.isManual = state.exposureLocked
        state.focusLocked = device.focusMode == .locked && device.isLockingFocusWithCustomLensPositionSupported
        state.whiteBalanceLocked = device.whiteBalanceMode == .locked && device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        state.supportsManualExposure = device.isExposureModeSupported(.custom)
        state.supportsFocus = device.isFocusModeSupported(.locked) && device.isLockingFocusWithCustomLensPositionSupported
        state.supportsWhiteBalance = device.isWhiteBalanceModeSupported(.locked) && device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        state.isoRange = Double(format.minISO)...Double(format.maxISO)
        state.evRange = Double(device.minExposureTargetBias)...Double(device.maxExposureTargetBias)
        let lower = format.minExposureDuration.seconds
        let limit = state.mode == .video ? device.activeVideoMinFrameDuration.seconds : format.maxExposureDuration.seconds
        let upper = min(format.maxExposureDuration.seconds, limit)
        state.shutterRange = lower.isFinite && upper.isFinite && lower > 0 && lower <= upper ? lower...upper : nil
        state.apertureRange = nil
        if #available(iOS 27.0, *), format.maxLensAperture > format.minLensAperture {
            state.apertureRange = Double(format.minLensAperture)...Double(format.maxLensAperture)
        }
    }

    private func allowsSuggestion(on device: AVCaptureDevice, version: UInt64) -> Bool {
        state.configurationID == version && state.isRunning && !state.permissionDenied
            && session.isRunning && !session.isInterrupted && lockRecovery == .normal
            && input?.device === device && device.isConnected && device.uniqueID == state.lens?.id
            && !state.hasParameterLock && !state.isRecording && recordingID == nil && !movie.isRecording
            && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    func adjust(_ parameter: CameraParameter, version: UInt64, permit: SuggestionPermit? = nil) throws {
        defer { permit?.revoke() }
        if case .reset = parameter, permit == nil, !state.isRunning,
           state.configurationID == version, state.hasParameterLock,
           pendingPhotos.isEmpty, recordingID == nil {
            // The previous device may have been detached for AR. Apply the reset on the next input.
            lockRecovery = .resetOnStart
            state.clearParameterLocks()
            state.errorMessage = nil
            return
        }
        guard state.isRunning, state.configurationID == version, let device = input?.device,
              pendingPhotos.isEmpty else { throw CameraError("设备配置已改变，请重新确认。") }
        let expired = CameraError("拍摄条件已变化，建议未应用。")
        if let permit {
            switch parameter {
            case .exposure, .aperture, .bias: break
            default: throw expired
            }
            guard permit.isCurrent(), allowsSuggestion(on: device, version: version) else { throw expired }
        }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        readParameters(device)
        func write(_ mutation: () -> Void) throws {
            guard let permit else { mutation(); return }
            guard allowsSuggestion(on: device, version: version), permit.commit(mutation) else { throw expired }
        }
        let invalid = CameraError("设备不支持此参数或已超出可用范围。")
        switch parameter {
        case .exposure(let iso, let shutter):
            guard state.supportsManualExposure, state.isoRange?.contains(iso) == true,
                  state.shutterRange?.contains(shutter) == true else { throw invalid }
            let duration = CMTime(seconds: shutter, preferredTimescale: 1_000_000_000)
            guard duration >= device.activeFormat.minExposureDuration, duration <= device.activeFormat.maxExposureDuration,
                  state.mode != .video || duration <= device.activeVideoMinFrameDuration else { throw invalid }
            if #available(iOS 27.0, *), !device.activeFormat.supportsExposureModeCustom(
                lensAperture: AVCaptureDevice.currentLensAperture, duration: duration, iso: Float(iso)
            ) { throw invalid }
            try write { device.setExposureModeCustom(duration: duration, iso: Float(iso), completionHandler: nil) }
        case .aperture(let aperture):
            guard #available(iOS 27.0, *), state.apertureRange?.contains(aperture) == true,
                  state.supportsManualExposure,
                  device.activeFormat.supportsExposureModeCustom(lensAperture: Float(aperture),
                        duration: AVCaptureDevice.currentExposureDuration, iso: AVCaptureDevice.currentISO)
            else { throw invalid }
            try write {
                device.setExposureModeCustom(lensAperture: Float(aperture),
                            duration: AVCaptureDevice.currentExposureDuration, iso: AVCaptureDevice.currentISO,
                            completionHandler: nil)
            }
        case .bias(let ev):
            guard !state.exposureLocked, state.evRange?.contains(ev) == true else { throw invalid }
            try write { device.setExposureTargetBias(Float(ev), completionHandler: nil) }
        case .focus(let position):
            guard let position else {
                guard device.isFocusModeSupported(.continuousAutoFocus) else { throw invalid }
                device.focusMode = .continuousAutoFocus
                break
            }
            guard state.supportsFocus, (0...1).contains(position) else { throw invalid }
            device.setFocusModeLocked(lensPosition: Float(position), completionHandler: nil)
        case .whiteBalance(let kelvin):
            guard let kelvin else {
                guard device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) else { throw invalid }
                device.whiteBalanceMode = .continuousAutoWhiteBalance
                break
            }
            guard state.supportsWhiteBalance, (2500...10000).contains(kelvin) else { throw invalid }
            let gains = device.deviceWhiteBalanceGains(for: .init(temperature: Float(kelvin), tint: 0))
            guard [gains.redGain, gains.greenGain, gains.blueGain].allSatisfy({ $0 >= 1 && $0 <= device.maxWhiteBalanceGain })
            else { throw invalid }
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        case .reset:
            resetHardwareParameters(device)
        }
        readParameters(device)
        state.errorMessage = nil
    }

    // Caller holds the device configuration lock.
    func resetHardwareParameters(_ device: AVCaptureDevice) {
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.minExposureTargetBias <= 0, device.maxExposureTargetBias >= 0 {
            device.setExposureTargetBias(0, completionHandler: nil)
        }
    }
}
