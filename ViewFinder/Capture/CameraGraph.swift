import AVFoundation
import UIKit

extension UIInterfaceOrientation {
    // Both enums name the side with the charging port. UIDeviceOrientation reverses left/right.
    var cameraOrientation: AVCaptureVideoOrientation {
        switch self {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }
}

extension CameraEngine {
    func change(_ edit: (inout CameraState) -> Void) throws {
        guard state.isRunning, recordingID == nil, pendingPhotos.isEmpty else {
            throw CameraError("拍摄期间无法切换配置。")
        }
        guard !state.hasParameterLock else { throw CameraError("请先手动解除参数锁，再更改采集配置。") }
        let previous = state
        var next = previous
        edit(&next)
        do {
            try install(next)
        } catch {
            let reason = error.localizedDescription
            do { try install(previous) }
            catch {
                stop()
                throw CameraError("切换失败且无法恢复原配置，请重新进入取景。\(reason)")
            }
            throw CameraError("已恢复原配置。\(reason)")
        }
    }

    func install(_ requested: CameraState) throws {
        let version = state.configurationID
        do {
            try configureGraph(requested, attachAnalysis: true)
        } catch {
            guard lockRecovery != .awaitingReset, state.configurationID != version,
                  session.outputs.contains(analysis) else { throw error }
            // Retry only the original capture request. Never relax its lens, format or audio.
            try configureGraph(requested, attachAnalysis: false)
            state.statusMessage = "分析支路不可用，已保留拍摄配置。"
        }
    }

    private func configureGraph(_ requested: CameraState, attachAnalysis: Bool) throws {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              let lens = requested.lens,
              let device = AVCaptureDevice(uniqueID: lens.id), !device.isVirtualDevice,
              device.isConnected else { throw CameraError("所选物理镜头不可用。") }
        let video = try AVCaptureDeviceInput(device: device)
        let profiles = MovieFormats.profiles(for: device)
        var selected = requested.movieProfile
        if requested.mode == .video {
            if let saved = selected {
                selected = saved.match(in: profiles)
            } else {
                selected = profiles.first(where: { $0.isBaseline })
            }
            guard selected != nil else {
                throw CameraError("此镜头不支持所选视频规格。请切回原镜头，在视频模式调整规格后再换镜头。")
            }
        }
        var audio: AVCaptureDeviceInput?
        if requested.mode == .video, !requested.isMuted, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let microphone = AVCaptureDevice.default(for: .audio) {
            audio = try AVCaptureDeviceInput(device: microphone)
        }

        photoHardware.detach()
        invalidateFrames()
        state.isRunning = false
        publish(state)
        if session.isRunning { session.stopRunning() }
        let version = state.configurationID
        photo = AVCapturePhotoOutput()
        movie = AVCaptureMovieFileOutput()
        analysis = AVCaptureVideoDataOutput()
        let primary: AVCaptureOutput = requested.mode == .photo ? photo : movie
        try configure {
            session.outputs.forEach(session.removeOutput)
            session.inputs.forEach(session.removeInput)
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            guard session.canAddInput(video) else { throw CameraError("镜头输入无法接入。") }
            session.addInput(video)
            input = video
            if let audio {
                guard session.canAddInput(audio) else { throw CameraError("麦克风无法接入。请检查设备或明确选择静音。") }
                session.addInput(audio)
            }
            if requested.mode == .video, let selected {
                guard session.canSetSessionPreset(.inputPriority) else { throw CameraError("无法启用所选视频规格。") }
                session.sessionPreset = .inputPriority
                try MovieFormats.configure(selected, device: device)
            } else {
                guard session.canSetSessionPreset(.photo) else { throw CameraError("此镜头无法配置照片。") }
                session.sessionPreset = .photo
                if device.activeFormat.supportedColorSpaces.contains(.sRGB) {
                    try device.lockForConfiguration()
                    device.activeColorSpace = .sRGB
                    device.unlockForConfiguration()
                }
            }
            guard session.canAddOutput(primary) else { throw CameraError("当前格式无法添加拍摄输出。") }
            session.addOutput(primary)
            if requested.mode == .photo {
                #if DEBUG
                if photo.isAppleProRAWSupported { photo.isAppleProRAWEnabled = true }
                #endif
                photo.maxPhotoQualityPrioritization = .balanced
            }
        }

        if attachAnalysis,
           !device.activeFormat.unsupportedCaptureOutputClasses.contains(where: { $0 == AVCaptureVideoDataOutput.self }),
           session.canAddOutput(analysis) {
            configure {
                session.addOutput(analysis)
                if analysis.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_32BGRA) {
                    analysis.automaticallyConfiguresOutputBufferDimensions = false
                    analysis.deliversPreviewSizedOutputBuffers = true
                    analysis.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    analysis.alwaysDiscardsLateVideoFrames = true
                } else {
                    session.removeOutput(analysis)
                }
            }
        }
        if requested.mode == .video, let selected, !MovieFormats.matches(selected, device: device),
           session.outputs.contains(analysis) {
            try configure {
                session.removeOutput(analysis)
                try MovieFormats.configure(selected, device: device)
            }
        }

        state = requested
        state.configurationID = version
        state.isRunning = false
        state.canAnalyze = false
        state.photoMetadata = PhotoMetadataStatus()
        state.errorMessage = nil
        state.statusMessage = nil
        state.movieProfiles = profiles
        state.hasAudioInput = false
        try installZoom(on: device)
        if requested.mode == .photo {
            try preparePhoto(device)
        } else {
            guard let selected, MovieFormats.matches(selected, device: device) else {
                throw CameraError("设备实际帧率或色彩与所选规格不一致。")
            }
            state.movieProfile = selected
            state.movieCodecs = MovieFormats.codecs(for: movie)
            let preferred = state.movieCodecs.first { $0.type == .hevc }
            guard let codec = requested.movieCodec ?? preferred ?? state.movieCodecs.first else {
                throw CameraError("未找到与当前规格兼容的编码。")
            }
            guard state.movieCodecs.contains(codec) else {
                throw CameraError("所选编码与当前规格不兼容。请切回原镜头，在视频模式修改编码后再切换。")
            }
            try MovieFormats.apply(codec, to: movie)
            state.movieCodec = codec
        }
        monitorRotation(on: device)
        try applyOrientation()
        if lockRecovery == .resetOnStart {
            try device.lockForConfiguration()
            resetHardwareParameters(device)
            device.unlockForConfiguration()
        }
        // Only request metadata on the existing analysis connection, before startRunning.
        // Never change stabilization, camera, dimensions or format to obtain it.
        if state.mode == .photo, let link = analysis.connection(with: .video),
           link.isCameraIntrinsicMatrixDeliverySupported {
            link.isCameraIntrinsicMatrixDeliveryEnabled = true
        }
        session.startRunning()
        if (!session.isRunning || primary.connection(with: .video)?.isActive != true),
           state.mode == .photo, let link = analysis.connection(with: .video),
           link.isCameraIntrinsicMatrixDeliveryEnabled {
            session.stopRunning()
            link.isCameraIntrinsicMatrixDeliveryEnabled = false
            session.startRunning()
        }
        guard session.isRunning, primary.connection(with: .video)?.isActive == true else {
            session.stopRunning()
            throw CameraError("相机连接未激活，无法拍摄。")
        }
        if state.mode == .photo {
            guard ZoomSource.matches(Double(device.videoZoomFactor), target: state.zoomFactor),
                  availablePhotoFormats(device).contains(state.photoFormat) else {
                throw CameraError("相机启动后未保持照片倍率或格式。")
            }
            state.zoomFactor = Double(device.videoZoomFactor)
            state.zoomSources = ZoomSource.discover(lenses: state.lenses, active: device)
        }
        state.isRunning = true
        state.hasAudioInput = movie.connection(with: .audio)?.isActive == true
        if state.mode == .video, !state.isMuted, !state.hasAudioInput {
            state.statusMessage = "请允许麦克风或手动选择静音录像。"
        }
        readParameters(device)
        try verifyRestoredLocks(requested)
        enableFrames()
    }

    func refreshPhotoMetadata() {
        guard state.mode == .photo, state.isRunning, session.isRunning else {
            state.photoMetadata = PhotoMetadataStatus()
            return
        }
        let link = analysis.connection(with: .video)
        state.photoMetadata = PhotoMetadataStatus(
            intrinsicsSupported: link?.isCameraIntrinsicMatrixDeliverySupported == true,
            intrinsicsEnabled: link?.isCameraIntrinsicMatrixDeliveryEnabled == true,
            depthSupported: photo.isDepthDataDeliverySupported,
            depthEnabled: photo.isDepthDataDeliveryEnabled
        )
    }

    func verifyRestoredLocks(_ requested: CameraState) throws {
        if lockRecovery == .resetOnStart {
            guard state.hasParameterLock else {
                lockRecovery = .normal
                return
            }
        } else if state.retainsLocks(of: requested) {
            return
        } else {
            // Restore the user's original snapshot without reviving its expired frame mapping.
            let version = state.configurationID
            state = requested
            state.configurationID = version
        }
        lockRecovery = .awaitingReset
        state.isRunning = false
        state.canAnalyze = false
        if session.isRunning { session.stopRunning() }
        throw CameraError("设备未保留已锁定参数，已暂停拍摄，请重新确认。")
    }

    func configure(_ body: () throws -> Void) rethrows {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        try body()
    }

    func rotate(to next: UIInterfaceOrientation) throws {
        guard next != .unknown, next != orientation else { return }
        orientation = next
        try rotationChanged()
    }

    func monitorRotation(on device: AVCaptureDevice) {
        rotationObservers.removeAll()
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        guard state.mode == .photo else { return }
        // The OS delivers KVO on the main queue. Re-read both angles on the session queue,
        // ignoring already queued events for a former camera or detached preview.
        let changed: (AVCaptureDevice.RotationCoordinator, NSKeyValueObservedChange<CGFloat>) -> Void = {
            [weak self] current, _ in
            self?.perform { engine in
                guard engine.rotationCoordinator === current else { return }
                try engine.rotationChanged()
            }
        }
        rotationObservers.append(coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, changeHandler: changed))
        if #unavailable(iOS 27.0) {
            rotationObservers.append(coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, changeHandler: changed))
        }
    }

    func rotationChanged() throws {
        guard state.isRunning else { return }
        invalidateFrames()
        rotationPending = true
        guard recordingID == nil, pendingPhotos.isEmpty else { return }
        try applyOrientation()
        enableFrames()
    }

    func applyOrientation() throws {
        guard let coordinator = rotationCoordinator, coordinator.device === input?.device,
              let main = (state.mode == .photo ? photo as AVCaptureOutput : movie).connection(with: .video)
        else { throw CameraError("视频连接不可用。") }
        let physical = coordinator.videoRotationAngleForHorizonLevelCapture
        let preview: CGFloat
        var layout = PhotoLayout(degrees: 0)
        if #available(iOS 27.0, *) {
            if state.mode == .photo, let resolved = PhotoLayout.resolve(interface: orientation, capture: physical, angle: {
                coordinator.videoRotationAngleRelative(toDeviceOrientation: $0.cameraOrientation)
            }) {
                layout = resolved
                preview = physical
            } else {
                preview = coordinator.videoRotationAngleRelative(toDeviceOrientation: orientation.cameraOrientation)
            }
        } else if state.mode == .photo, coordinator.previewLayer != nil {
            preview = coordinator.videoRotationAngleForHorizonLevelPreview
        } else {
            preview = physical
        }
        let capture = state.mode == .photo ? physical : preview
        guard main.isVideoRotationAngleSupported(capture) else { throw CameraError("当前输出不支持所需拍摄方向。") }
        for connection in [main, analysis.connection(with: .video)].compactMap({ $0 }) {
            let angle = connection === main ? capture : preview
            guard connection.isVideoRotationAngleSupported(angle) else {
                connection.isEnabled = false
                continue
            }
            connection.isEnabled = true
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            if connection.videoRotationAngle != angle { connection.videoRotationAngle = angle }
        }
        state.rotationAngle = preview
        state.photoLayout = layout
        state.captureRotationAngle = capture
        rotationPending = false
    }

    func refreshPhotoOrientation() throws {
        guard let coordinator = rotationCoordinator, coordinator.device === input?.device,
              let connection = photo.connection(with: .video) else { throw CameraError("照片方向不可用。") }
        // Device rotation need not change the interface (portrait lock). Sample at shutter time.
        let angle = coordinator.videoRotationAngleForHorizonLevelCapture
        guard connection.isVideoRotationAngleSupported(angle) else { throw CameraError("当前照片方向不受支持。") }
        if connection.videoRotationAngle != angle {
            guard pendingPhotos.isEmpty else { throw CameraError("正在完成上一方向的照片，请稍后重试。") }
            connection.videoRotationAngle = angle
        }
        if state.captureRotationAngle != angle {
            try rotationChanged()
        }
    }
}
