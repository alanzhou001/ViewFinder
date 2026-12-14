import AVFoundation
import Observation
import UIKit

typealias CameraFrameHandler = (CMSampleBuffer, UInt64) -> Void

@MainActor
@Observable
final class CameraController {
    private(set) var state = CameraState()
    private var metrics = CaptureMetrics()
    var metricsReport: String { metrics.report }
    let session: AVCaptureSession
    private let engine: CameraEngine

    init() {
        let engine = CameraEngine()
        self.engine = engine
        session = engine.session
        engine.publish = { [weak self] snapshot in
            DispatchQueue.main.async { self?.state = snapshot }
        }
        engine.note = { [weak self] event in
            DispatchQueue.main.async { self?.metrics.record(event) }
        }
    }

    #if DEBUG
    // Render the actual controls against a fixture without starting a capture session.
    convenience init(previewState: CameraState) {
        self.init()
        state = previewState
    }
    #endif

    deinit { engine.perform { $0.stop() } }

    func start() { engine.perform { try $0.start() } }
    func stop() { stopSession(handoff: nil) }
    func stopForHandoff(_ completion: @escaping () -> Void) {
        stopSession(handoff: completion)
    }

    private func stopSession(handoff: (() -> Void)?) {
        // Obtain time synchronously on the main actor, before the scene can be suspended.
        let protection = CameraWriteProtection()
        protection.begin()
        engine.perform { engine in
            if let handoff { engine.handoffs.append(handoff) }
            engine.afterWrites.append { DispatchQueue.main.async { protection.end() } }
            engine.stop()
        }
    }
    func setThumbnailHandler(_ handler: ((Int64, CGImage) -> Void)?) {
        engine.perform { $0.thumbnailHandler = handler }
    }
    func shutter(intent: CaptureIntent = .init(task: UUID(), mode: .quick, target: nil, enabled: false, locked: false),
                 calibration: CalibrationShot? = nil) {
        let press = CaptureTiming(pressed: CaptureMetrics.now, intent: intent, state: state)
        engine.perform { engine in
            var timing = press
            defer { engine.note(.attempt(timing)) }
            engine.finishZoom()
            guard engine.state.configurationID == timing.group.version ||
                    engine.zoomPreviousVersion == timing.group.version else {
                throw CameraError("取景配置已改变，请确认后重新拍摄。")
            }
            if engine.state.configurationID != timing.group.version {
                timing = CaptureTiming(pressed: press.pressed, intent: press.intent, state: engine.state)
            }
            try engine.takePhoto(timing: &timing, calibration: calibration)
        }
    }
    func startRecording() { capture { try $0.record() } }
    func stopRecording() { engine.perform { $0.endRecording() } }
    func setOrientation(_ orientation: UIInterfaceOrientation) {
        engine.perform { try $0.rotate(to: orientation) }
    }
    func bindPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        engine.perform { [weak layer] engine in
            guard let layer else { return }
            engine.previewLayer = layer
            if #available(iOS 27.0, *) { return }
            guard engine.state.mode == .photo, engine.state.isRunning,
                  let device = engine.input?.device else { return }
            engine.monitorRotation(on: device)
            try engine.rotationChanged()
        }
    }
    func setFrameHandler(_ handler: CameraFrameHandler?) {
        engine.perform { $0.updateHandler(handler) }
    }
    func setMode(_ mode: CameraMode) {
        engine.perform { try $0.change { $0.mode = mode } }
    }
    func selectLens(_ lens: CameraLens) {
        let version = state.configurationID
        engine.perform { engine in
            guard engine.state.configurationID == version, engine.state.lenses.contains(lens) else {
                throw CameraError("镜头选项已失效，请重新选择。")
            }
            try engine.change {
                $0.lens = lens
                $0.zoomFactor = 1
            }
        }
    }
    func selectZoom(_ option: ZoomOption) {
        engine.perform { try $0.selectZoom(option) }
    }
    func zoom(_ gesture: ZoomGesture, scale: Double, ended: Bool) {
        engine.enqueueZoom(gesture, scale: scale, ended: ended)
    }
    func cancelZoom(_ gesture: ZoomGesture) { engine.cancelZoom(gesture) }
    func setMuted(_ muted: Bool) {
        engine.perform { try $0.change { $0.isMuted = muted } }
    }
    func selectPhotoFormat(_ format: PhotoFormat) {
        engine.perform { try $0.setPhoto(format: format) }
    }
    func selectPhotoSize(_ size: PhotoSize) {
        engine.perform { try $0.setPhoto(size: size) }
    }
    func selectMovieProfile(_ profile: MovieProfile) {
        engine.perform { try $0.change { $0.movieProfile = profile } }
    }
    func selectMovieCodec(_ codec: MovieCodec) {
        engine.perform { try $0.change { $0.movieCodec = codec } }
    }
    func setExposure(iso: Double, shutter: Double) { adjust(.exposure(iso, shutter)) }
    func setAperture(_ value: Double) { adjust(.aperture(value)) }
    func setExposureBias(_ ev: Double) { adjust(.bias(ev)) }
    func setFocus(_ position: Double?) { adjust(.focus(position)) }
    func setWhiteBalance(_ kelvin: Double?) { adjust(.whiteBalance(kelvin)) }
    func resetParameters() { adjust(.reset) }

    // Only called after a user confirms a suggestion from the current preview.
    func applySuggestion(_ adjustment: GuidanceAdjustment, permit: SuggestionPermit) {
        guard permit.claim() else { return }
        let version = state.configurationID
        let parameter: CameraParameter
        switch adjustment {
        case .ev(let ev): parameter = .bias(ev)
        case .exposure(let iso, let shutter): parameter = .exposure(iso, shutter)
        case .aperture(let value): parameter = .aperture(value)
        }
        engine.perform { try $0.adjust(parameter, version: version, permit: permit) }
    }

    private func capture(_ action: @escaping (CameraEngine) throws -> Void) {
        let version = state.configurationID
        engine.perform { engine in
            guard engine.state.configurationID == version else {
                throw CameraError("取景配置已改变，请确认后重新拍摄。")
            }
            try action(engine)
        }
    }

    private func adjust(_ parameter: CameraParameter) {
        let version = state.configurationID
        engine.perform { try $0.adjust(parameter, version: version) }
    }
}

@MainActor
private final class CameraWriteProtection {
    private var identifier = UIBackgroundTaskIdentifier.invalid
    private var timeout: Task<Void, Never>?

    func begin() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "ViewFinder.originals") { [weak self] in
            self?.end()
        }
        guard identifier != .invalid else { return }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) }
            catch { return }
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        timeout?.cancel()
        timeout = nil
        let task = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }
}

// A new delegate for each mapping keeps queued frames tagged with their original version.
private final class FrameReceiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let earliest = FrameSample.now
    let version: UInt64
    let handler: CameraFrameHandler

    init(version: UInt64, handler: @escaping CameraFrameHandler) {
        self.version = version
        self.handler = handler
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard CMSampleBufferGetPresentationTimeStamp(buffer).seconds >= earliest else { return }
        handler(buffer, version)
    }
}

// Session, graph, mutable state and delegate lifetimes are confined to queue.
// The view may only attach its preview layer to session.
final class CameraEngine: @unchecked Sendable {
    enum LockRecovery { case normal, awaitingReset, resetOnStart }
    var lockRecovery = LockRecovery.normal
    let session = AVCaptureSession()
    let photoHardware = PhotoHardwareControl()
    var activeZoom: ZoomGesture?
    var zoomPreviousVersion: UInt64?
    var publish: (CameraState) -> Void = { _ in }
    var note: (CaptureMetrics.Event) -> Void = { _ in }
    var state = CameraState()
    var input: AVCaptureDeviceInput?
    var photo = AVCapturePhotoOutput()
    var movie = AVCaptureMovieFileOutput()
    var analysis = AVCaptureVideoDataOutput()
    var writers: [UUID: CaptureWriter] = [:]
    var pendingPhotos = Set<UUID>()
    var recordingID: UUID?
    var stopRequested = false
    var wantsRunning = false
    var handoffs: [() -> Void] = []
    var afterWrites: [() -> Void] = []
    var thumbnailHandler: ((Int64, CGImage) -> Void)?
    var thumbnailSequence: Int64 = 0
    var orientation: UIInterfaceOrientation = .portrait
    weak var previewLayer: AVCaptureVideoPreviewLayer?
    var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    var rotationObservers: [NSKeyValueObservation] = []
    var rotationPending = false
    private var receiver: FrameReceiver?
    private var handler: CameraFrameHandler?
    private var observations: [NSObjectProtocol] = []
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "ViewFinder.camera.session", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "ViewFinder.camera.analysis", qos: .userInitiated)

    deinit {
        observations.forEach(NotificationCenter.default.removeObserver)
        timer?.cancel()
    }

    func perform(_ action: @escaping (CameraEngine) throws -> Void) {
        queue.async { [self] in
            do { try action(self) }
            catch { state.errorMessage = error.localizedDescription }
            if writers.isEmpty, !afterWrites.isEmpty {
                let callbacks = afterWrites
                afterWrites.removeAll()
                callbacks.forEach { $0() }
            }
            state.isZooming = activeZoom != nil
            photoHardware.sync(self, queue: queue)
            publish(state)
        }
    }

    func updateHandler(_ handler: CameraFrameHandler?) {
        self.handler = handler
        if state.canAnalyze, let handler {
            let delegate = FrameReceiver(version: state.configurationID, handler: handler)
            receiver = delegate
            analysis.setSampleBufferDelegate(delegate, queue: frameQueue)
        } else {
            analysis.setSampleBufferDelegate(nil, queue: nil)
            receiver = nil
        }
    }

    func invalidateFrames() {
        activeZoom?.close()
        activeZoom = nil
        zoomPreviousVersion = nil
        state.configurationID &+= 1
        state.canAnalyze = false
        updateHandler(handler)
    }

    func enableFrames() {
        refreshPhotoMetadata()
        state.canAnalyze = state.isRunning && state.photoDirectionMatchesPreview && !rotationPending
            && analysis.connection(with: .video)?.isActive == true
            && analysis.connection(with: .video)?.isEnabled == true
        updateHandler(handler)
    }

    func start() throws {
        guard handoffs.isEmpty else { return }
        guard lockRecovery != .awaitingReset else { throw CameraError("参数锁已失效，请先明确解除参数锁。") }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            stop()
            state.permissionDenied = true
            throw CameraError("请先允许相机访问。")
        }
        state.permissionDenied = false
        wantsRunning = true
        guard !state.isRunning || !session.isRunning else {
            if state.mode == .video, !state.isMuted, !state.isRecording, !state.hasAudioInput,
               AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
                try change { _ in }
            }
            return
        }
        guard recordingID == nil, pendingPhotos.isEmpty else { return }
        if observations.isEmpty { observeSession() }
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .unspecified
        ).devices.filter { !$0.isVirtualDevice }
        state.lenses = devices.map { device in
            let title: String
            switch (device.position, device.deviceType) {
            case (.back, .builtInWideAngleCamera): title = "主摄"
            case (.back, .builtInUltraWideCamera): title = "超广角"
            case (.back, .builtInTelephotoCamera): title = "长焦"
            case (.front, .builtInWideAngleCamera): title = "前置"
            default: title = device.localizedName
            }
            return CameraLens(id: device.uniqueID, title: title, isFront: device.position == .front)
        }
        if state.lens == nil {
            let main = devices.first { $0.deviceType == .builtInWideAngleCamera && $0.position == .back }
            state.lens = state.lenses.first { $0.id == main?.uniqueID }
        }
        do { try install(state) }
        catch {
            stop()
            throw error
        }
        if timer == nil {
            let clock = DispatchSource.makeTimerSource(queue: queue)
            clock.schedule(deadline: .now(), repeating: .milliseconds(500))
            clock.setEventHandler { [weak self] in
                guard let self, self.state.isRunning, let device = self.input?.device else { return }
                self.readParameters(device)
                self.photoHardware.sync(self, queue: self.queue)
                self.publish(self.state)
            }
            clock.resume()
            timer = clock
        }
    }

    func stop() {
        photoHardware.detach()
        wantsRunning = false
        invalidateFrames()
        state.isRunning = false
        timer?.cancel()
        timer = nil
        endRecording()
        // Keep the session alive until AVFoundation finishes any in-flight file.
        guard recordingID == nil, pendingPhotos.isEmpty else { return }
        if session.isRunning { session.stopRunning() }
        rotationObservers.removeAll()
        rotationCoordinator = nil
        if !handoffs.isEmpty {
            configure {
                session.outputs.forEach(session.removeOutput)
                session.inputs.forEach(session.removeInput)
                input = nil
            }
            let callbacks = handoffs
            handoffs.removeAll()
            DispatchQueue.main.async { callbacks.forEach { $0() } }
        }
    }

    func observeSession() {
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.interruptionEndedNotification,
                     AVCaptureSession.runtimeErrorNotification] {
            observations.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) {
                [weak self] notification in
                let error = (notification.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription
                self?.perform { engine in
                    guard engine.wantsRunning else { return }
                    if name == AVCaptureSession.interruptionEndedNotification {
                        try engine.start()
                    } else {
                        engine.invalidateFrames()
                        engine.state.isRunning = false
                        engine.endRecording()
                        engine.state.errorMessage = error ?? "相机已中断，请等待设备恢复。"
                    }
                }
            })
        }
    }
}
