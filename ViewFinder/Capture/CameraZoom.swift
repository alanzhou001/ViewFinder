import AVFoundation

/// Only the display scale comes from a multi-camera device. The session always owns a physical input.
struct ZoomSource {
    let lens: CameraLens
    let base: Double
    let range: ClosedRange<Double>
    let secondary: [Double]
    let relativeOnly: Bool
    var supportedSizes: Set<PhotoSize>?

    static func label(_ factor: Double) -> String {
        factor.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    static func matches(_ actual: Double, target: Double) -> Bool {
        guard actual.isFinite, target.isFinite, actual >= 1, target >= 1 else { return false }
        // Permit small quantization in the readback, never an approximate Bayer baseline.
        // The UI and shutter always consume the actual value.
        if target == 1 { return actual == 1 }
        return abs(actual - target) <= max(0.005, target * 0.001)
    }

    static func displayBases(ids: [String], switches: [Double], wide: String,
                             multiplier: Double?) -> [String: Double] {
        let steps = [1] + switches
        guard ids.count == steps.count, Set(ids).count == ids.count,
              let index = ids.firstIndex(of: wide),
              zip(steps, steps.dropFirst()).allSatisfy({ $0 < $1 && $1.isFinite }) else { return [:] }
        // iOS 17 has no system display multiplier. Anchor the scale to the wide camera there.
        let scale = multiplier ?? (1 / steps[index])
        let bases = steps.map { $0 * scale }
        guard bases.allSatisfy({ $0.isFinite && $0 > 0 }) else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(ids, bases))
    }

    static func range(for device: AVCaptureDevice) -> ClosedRange<Double>? {
        let lower = Double(device.minAvailableVideoZoomFactor)
        let upper = Double(device.maxAvailableVideoZoomFactor)
        let maximum = Double(device.activeFormat.videoMaxZoomFactor)
        guard lower.isFinite, upper.isFinite, maximum.isFinite, lower >= 1,
              lower <= upper, lower <= maximum else { return nil }
        return lower...min(upper, maximum)
    }

    static func discover(lenses: [CameraLens], active: AVCaptureDevice) -> [ZoomSource] {
        var bases: [String: Double] = [:]
        if active.position == .back {
            let virtual = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera],
                mediaType: .video, position: .back
            ).devices.sorted { $0.constituentDevices.count > $1.constituentDevices.count }
            for device in virtual {
                let members = device.constituentDevices
                guard let wide = members.first(where: { $0.deviceType == .builtInWideAngleCamera }),
                      members.contains(where: { $0.uniqueID == active.uniqueID }) else { continue }
                var scale: Double?
                if #available(iOS 18.0, *) { scale = Double(device.displayVideoZoomFactorMultiplier) }
                bases = displayBases(ids: members.map(\.uniqueID),
                    switches: device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue),
                    wide: wide.uniqueID, multiplier: scale)
                if !bases.isEmpty { break }
            }
        }
        let relativeOnly = bases.isEmpty
        if relativeOnly {
            // A physical camera without a verified cross-lens mapping offers only local crops.
            bases[active.uniqueID] = 1
            if #available(iOS 18.0, *) {
                let scale = Double(active.displayVideoZoomFactorMultiplier)
                if scale.isFinite && scale > 0 { bases[active.uniqueID] = scale }
            }
        }
        return lenses.compactMap { lens -> ZoomSource? in
            guard let base = bases[lens.id],
                  let device = AVCaptureDevice(uniqueID: lens.id), device.isConnected,
                  !device.isVirtualDevice, device.position == active.position,
                  let range = range(for: device) else { return nil }
            var source = ZoomSource(lens: lens, base: base, range: range,
                secondary: device.activeFormat.secondaryNativeResolutionZoomFactors.map { Double($0) },
                relativeOnly: relativeOnly)
            if lens.id != active.uniqueID {
                // Being advertised is necessary but insufficient. Recheck the installed .photo graph.
                source.supportedSizes = Set(device.formats.flatMap(\.supportedMaxPhotoDimensions).map(PhotoSize.init))
            }
            return source
        }.sorted { $0.base < $1.base }
    }
}

struct ZoomOption: Identifiable, Equatable {
    let lens: CameraLens
    let factor: Double
    let configurationID: UInt64
    let title: String
    let detail: String
    let isSelected: Bool
    let reason: String?
    var isEnabled: Bool { reason == nil }
    var subtitle: String { factor == 1 ? lens.title : lens.title + "裁切" }
    var id: String { "\(lens.id)-\(factor)" }
}

extension PhotoFormat {
    var requiresUnzoomedSensor: Bool { hasRAW && !isProRAW }
}

extension CameraState {
    private var zoomSource: ZoomSource? { zoomSources.first { $0.lens == lens } }
    var displayZoomFactor: Double { (zoomSource?.base ?? 1) * zoomFactor }

    private var zoomBlocked: String? {
        if !isRunning || permissionDenied || mode != .photo { return "照片取景尚未就绪。" }
        if hasParameterLock { return "请先解除参数锁。" }
        if photoInFlight || isRecording || isBusy { return "拍摄期间无法变焦。" }
        return nil
    }

    var zoomRange: ClosedRange<Double>? {
        guard zoomBlocked == nil, !photoFormat.requiresUnzoomedSensor,
              let range = zoomSource?.range, range.upperBound > range.lowerBound else { return nil }
        return range
    }

    var zoomOptions: [ZoomOption] {
        guard mode == .photo else { return [] }
        var options: [ZoomOption] = []
        let currentTitle = ZoomSource.label(displayZoomFactor)
        for (index, source) in zoomSources.enumerated() {
            let nextBase = zoomSources.indices.contains(index + 1) ? zoomSources[index + 1].base : .infinity
            // Prefer each real lens at full field, even when its scale is not a standard preset.
            var factors: [Double] = [1]
            for display in [0.5, 1, 2, 4, 8] where display > source.base && display < nextBase {
                factors.append(display / source.base)
            }
            for factor in factors where source.range.contains(factor) {
                let title = ZoomSource.label(source.base * factor)
                let kind = factor == 1 ? "原生镜头" : "裁切 \(ZoomSource.label(factor))"
                var text = source.relativeOnly ? "当前镜头 · \(kind)" : "\(source.lens.title) · \(kind)"
                if factor > 1 && source.secondary.contains(factor) { text += " · 设备报告支持原生采样" }
                var reason = zoomBlocked
                if reason == nil, photoFormat.requiresUnzoomedSensor && factor != 1 {
                    reason = "Bayer RAW 只允许镜头原生倍率。"
                }
                if reason == nil, let photoSize, source.supportedSizes?.contains(photoSize) == false {
                    reason = "所选镜头不支持 \(photoSize.title)，请先更改照片尺寸。"
                }
                // A tolerated readback difference can become visible after applying a telephoto
                // display multiplier. Keep the real readout visible when the labels disagree.
                let selected = lens == source.lens && currentTitle == title && ZoomSource.matches(zoomFactor, target: factor)
                options.append(.init(lens: source.lens, factor: factor, configurationID: configurationID,
                    title: title, detail: text, isSelected: selected,
                    reason: reason))
            }
        }
        return options
    }
}

extension CameraEngine {
    func installZoom(on device: AVCaptureDevice) throws {
        state.zoomSources = []
        if state.mode == .video { state.zoomFactor = 1 }
        guard device.videoZoomFactor != state.zoomFactor else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        try writeZoom(state.zoomFactor, on: device)
        state.zoomFactor = Double(device.videoZoomFactor)
    }

    private func writeZoom(_ factor: Double, on device: AVCaptureDevice) throws {
        guard !device.isVirtualDevice, device.isConnected, !device.isRampingVideoZoom,
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              ZoomSource.range(for: device)?.contains(factor) == true,
              state.mode != .photo || !state.photoFormat.requiresUnzoomedSensor || factor == 1 else {
            throw CameraError("镜头或当前格式不支持此倍率。")
        }
        device.videoZoomFactor = CGFloat(factor)
        guard ZoomSource.matches(Double(device.videoZoomFactor), target: factor) else {
            throw CameraError("镜头未保持所选倍率。")
        }
    }

    func selectZoom(_ option: ZoomOption) throws {
        guard option.isEnabled, state.zoomOptions.contains(option) else {
            throw CameraError("变焦选项已失效，请重新选择。")
        }
        try zoom(to: option.factor, lens: option.lens, version: option.configurationID)
    }

    func zoom(to factor: Double, lens: CameraLens?, version: UInt64, gesture: ZoomGesture? = nil) throws {
        guard let lens, state.configurationID == version, state.mode == .photo, state.canCapture,
              session.isRunning, !session.isInterrupted, !rotationPending,
              recordingID == nil, pendingPhotos.isEmpty, lockRecovery == .normal,
              let device = input?.device, state.lens?.id == device.uniqueID, device.isConnected,
              device.videoZoomFactor == state.zoomFactor, !state.hasParameterLock,
              gesture == nil || (lens == state.lens && gesture?.isFinished == false),
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            throw CameraError("取景条件已改变，请重新确认倍率。")
        }
        if lens != state.lens {
            readParameters(device)
            guard !state.hasParameterLock else { throw CameraError("请先解除参数锁。") }
            try change {
                $0.lens = lens
                $0.zoomFactor = factor
            }
            return
        }
        guard factor != state.zoomFactor else { return }
        let previous = state.zoomFactor
        try device.lockForConfiguration()
        let locked = device.exposureMode == .custom || device.exposureMode == .locked
            || (device.focusMode == .locked && device.isLockingFocusWithCustomLensPositionSupported)
            || (device.whiteBalanceMode == .locked && device.isLockingWhiteBalanceWithCustomDeviceGainsSupported)
        guard !locked, !state.hasParameterLock, state.configurationID == version,
              gesture?.isFinished != true,
              session.isRunning, !session.isInterrupted, device.videoZoomFactor == previous else {
            device.unlockForConfiguration()
            throw CameraError("变焦条件已改变，已取消操作。")
        }
        if gesture == nil || activeZoom !== gesture {
            invalidateFrames()
            if let gesture {
                activeZoom = gesture
                zoomPreviousVersion = version
            }
        }
        do {
            try writeZoom(factor, on: device)
            // Bayer eligibility changes when crossing native zoom. Don't re-enumerate
            // every codec for every non-native position of the same HEIC/JPEG drag.
            if gesture == nil || previous == 1 || device.videoZoomFactor == 1 || state.photoFormat.hasRAW {
                let formats = availablePhotoFormats(device)
                guard formats.contains(state.photoFormat) else { throw CameraError("当前格式不支持此倍率。") }
                state.photoFormats = formats
            }
            state.zoomFactor = Double(device.videoZoomFactor)
            state.errorMessage = nil
            device.unlockForConfiguration()
        } catch {
            if device.videoZoomFactor != previous { try? writeZoom(previous, on: device) }
            device.unlockForConfiguration()
            guard device.videoZoomFactor == previous else {
                stop()
                throw CameraError("无法恢复原倍率，已暂停取景。")
            }
            if gesture == nil { enableFrames() }
            throw error
        }
        if gesture == nil { enableFrames() }
    }
}
