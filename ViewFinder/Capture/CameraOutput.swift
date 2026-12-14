import AVFoundation

extension CameraEngine {
    private func rawType(for format: PhotoFormat, device: AVCaptureDevice) -> OSType? {
        guard format.hasRAW, photo.availableRawPhotoFileTypes.contains(.dng) else { return nil }
        let allowed = photo.supportedRawPhotoPixelFormatTypes(for: .dng)
        return photo.availableRawPhotoPixelFormatTypes.first { type in
            guard allowed.contains(type) else { return false }
            if format.isProRAW { return photo.isAppleProRAWEnabled && AVCapturePhotoOutput.isAppleProRAWPixelFormat(type) }
            return device.videoZoomFactor == 1 && photo.connection(with: .video)?.videoScaleAndCropFactor == 1
                && AVCapturePhotoOutput.isBayerRAWPixelFormat(type)
        }
    }

    private func supports(_ format: PhotoFormat, device: AVCaptureDevice) -> Bool {
        guard !format.isLive else { return false }
        #if !DEBUG
        guard !format.hasRAW else { return false }
        #endif
        if format.hasRAW, rawType(for: format, device: device) == nil { return false }
        if let codec = format.processedCodec {
            let fileType: AVFileType = codec == .hevc ? .heic : .jpg
            return photo.availablePhotoCodecTypes.contains(codec) && photo.availablePhotoFileTypes.contains(fileType)
                && photo.supportedPhotoCodecTypes(for: fileType).contains(codec)
        }
        return format.hasRAW
    }

    func availablePhotoFormats(_ device: AVCaptureDevice) -> [PhotoFormat] {
        PhotoFormat.allCases.filter { supports($0, device: device) }
    }

    func preparePhoto(_ device: AVCaptureDevice) throws {
        state.photoFormats = availablePhotoFormats(device)
        state.photoSizes = device.activeFormat.supportedMaxPhotoDimensions
            .filter { $0.width != 5712 || $0.height != 4284 }
            .map(PhotoSize.init).sorted { $0.width < $1.width }
        guard let maximum = state.photoSizes.last else { throw CameraError("设备未提供照片尺寸。") }
        photo.maxPhotoDimensions = maximum.dimensions
        if state.photoSize == nil { state.photoSize = state.photoSizes.first }
        guard state.photoFormats.contains(state.photoFormat),
              let size = state.photoSize, state.photoSizes.contains(size)
        else { throw CameraError("此镜头不支持所选照片格式或尺寸。请切回原镜头，在照片模式调整格式或尺寸后再换镜头。") }
    }

    func setPhoto(format: PhotoFormat? = nil, size: PhotoSize? = nil) throws {
        guard state.isRunning, state.mode == .photo, pendingPhotos.isEmpty,
              let device = input?.device, device.videoZoomFactor == state.zoomFactor,
              supports(format ?? state.photoFormat, device: device),
              state.photoFormats.contains(format ?? state.photoFormat),
              let selected = size ?? state.photoSize, state.photoSizes.contains(selected)
        else { throw CameraError("此时无法选择该照片格式或尺寸。") }
        state.photoFormat = format ?? state.photoFormat
        state.photoSize = selected
        state.errorMessage = nil
        invalidateFrames()
        enableFrames()
    }

    func takePhoto(timing: inout CaptureTiming, calibration: CalibrationShot? = nil) throws {
        guard state.mode == .photo, state.canCapture, !rotationPending, let device = input?.device,
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              device.uniqueID == state.lens?.id, device.videoZoomFactor == state.zoomFactor,
              !device.isRampingVideoZoom, photo.connection(with: .video)?.isActive == true,
              let size = state.photoSize, device.activeFormat.supportedMaxPhotoDimensions.contains(where: {
                  $0.width == size.dimensions.width && $0.height == size.dimensions.height
              }), supports(state.photoFormat, device: device)
        else { throw CameraError("拍摄条件已变化，请检查相机、格式及权限。") }
        guard photo.captureReadiness == .ready else { throw CameraError("相机正在处理，请稍后重试。") }
        try refreshPhotoOrientation()
        let format = state.photoFormat
        let processed = format.processedCodec.map { [AVVideoCodecKey: $0.rawValue] }
        let settings: AVCapturePhotoSettings
        if let raw = rawType(for: format, device: device) {
            settings = AVCapturePhotoSettings(rawPixelFormatType: raw, processedFormat: processed)
        } else {
            guard !format.hasRAW, let processed else { throw CameraError("所选 RAW 格式已不可用。") }
            settings = AVCapturePhotoSettings(format: processed)
        }
        settings.maxPhotoDimensions = size.dimensions
        // No depth request. Explicitly suppress depth embedding even if the output can supply it.
        settings.embedsDepthDataInPhoto = false
        settings.photoQualityPrioritization = format.quality(exposureMode: device.exposureMode,
                                                              exposureLocked: state.exposureLocked)
        let id = UUID()
        let requestID = settings.uniqueID
        timing.requestID = requestID
        let writer = try makeWriter(id: id, format: format, requestID: requestID)
        // Queue callbacks behind the submission so even immediate notifications see their row.
        writer.onTiming = { [weak self] event in self?.perform { $0.note(event) } }
        // AVFoundation promises uniqueness, but not ordering. Assign a separate shutter sequence.
        thumbnailSequence += 1
        let number = thumbnailSequence
        if let callback = thumbnailHandler {
            writer.onThumbnail = { resolvedID, image in
                guard resolvedID == requestID else { return }
                DispatchQueue.main.async { callback(number, image) }
            }
        }
        pendingPhotos.insert(id)
        state.photoInFlight = true
        state.statusMessage = "正在保存照片…"
        if let calibration, calibration.k.isCurrent(state: state, sampleTime: calibration.frame.time,
                                                            size: calibration.frame.size, now: CaptureMetrics.now) {
            writer.calibration = calibration
        }
        timing.submitted = CaptureMetrics.now
        photo.capturePhoto(with: settings, delegate: writer)
        timing.returned = CaptureMetrics.now
    }

    func record() throws {
        guard state.mode == .video, state.canCapture, !rotationPending, recordingID == nil, !movie.isRecording,
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              let device = input?.device, let profile = state.movieProfile, let codec = state.movieCodec,
              MovieFormats.matches(profile, device: device),
              let video = movie.connection(with: .video), video.isActive,
              movie.outputSettings(for: video)[AVVideoCodecKey] as? String == codec.type.rawValue else {
            throw CameraError("录像规格、权限或连接已变化，请重新检查。")
        }
        if !state.isMuted {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, movie.connection(with: .audio)?.isActive == true
            else { throw CameraError("未接入麦克风，需授权或明确选择静音。") }
        } else if movie.connection(with: .audio) != nil {
            throw CameraError("音轨尚未断开，无法静音录制。")
        }
        let id = UUID()
        let writer = try makeWriter(id: id, format: nil, requestID: nil)
        recordingID = id
        stopRequested = false
        state.isRecording = true
        state.statusMessage = "正在开始录像…"
        movie.startRecording(to: writer.movieURL, recordingDelegate: writer)
    }

    func endRecording() {
        guard recordingID != nil, !stopRequested else { return }
        stopRequested = true
        state.statusMessage = "正在结束录像…"
        if state.recordingStarted != nil, movie.isRecording { movie.stopRecording() }
    }

    private func makeWriter(id: UUID, format: PhotoFormat?, requestID: Int64?) throws -> CaptureWriter {
        state.errorMessage = nil
        let writer = try CaptureWriter(
            format: format, requiresAudio: format == nil && !state.isMuted, requestID: requestID,
            expectedProfile: format == nil ? state.movieProfile : nil,
            expectedCodec: format == nil ? state.movieCodec : nil,
            expectedRotationDegrees: Double(state.captureRotationAngle),
            staged: { [weak self] in self?.perform { try $0.staged(id) } },
            started: { [weak self] in
                self?.perform { engine in
                    guard engine.recordingID == id else { return }
                    engine.state.recordingStarted = Date()
                    if engine.stopRequested {
                        if engine.movie.isRecording { engine.movie.stopRecording() }
                    } else {
                        engine.state.statusMessage = engine.state.isMuted ? "静音录制中" : "有声录制中"
                    }
                }
            },
            // Keep the session owner alive if the screen leaves before AVFoundation finishes.
            // Clearing this entry breaks the temporary writer/owner retention cycle.
            finished: { [self] result in
                perform { engine in
                    engine.writers[id] = nil
                    switch result {
                    case .success(let message): engine.state.statusMessage = message
                    case .failure(let error):
                        engine.state.errorMessage = error.localizedDescription
                        engine.state.statusMessage = nil
                    }
                    try engine.staged(id)
                }
            })
        writers[id] = writer
        return writer
    }

    private func staged(_ id: UUID) throws {
        if recordingID == id {
            recordingID = nil
            state.isRecording = false
            state.recordingStarted = nil
            stopRequested = false
        } else if pendingPhotos.remove(id) == nil { return }
        state.photoInFlight = !pendingPhotos.isEmpty
        guard recordingID == nil, pendingPhotos.isEmpty else { return }
        if !wantsRunning { stop() }
        else if !state.isRunning, !session.isInterrupted { try start() }
        else if state.isRunning, rotationPending {
            try applyOrientation()
            enableFrames()
        }
    }
}
