import AVFoundation

struct HardwareZoomStatus: Equatable {
    var isInstalled = false
    var isEnabled = false
    var isActive = false
    var isFullscreen = false
}

/// This control can crop only the selected physical lens. The displayed scale
/// may coincide with another lens's native setting, but never selects it.
struct HardwareZoomScale: Equatable {
    let lens: CameraLens
    let base: Double
    let range: ClosedRange<Double>
    let displayed: ClosedRange<Float>
    let relativeOnly: Bool

    init?(_ state: CameraState) {
        guard state.mode == .photo, let lens = state.lens, !lens.isFront,
              let source = state.zoomSources.first(where: { $0.lens == lens }),
              source.base.isFinite, source.base > 0,
              source.range.lowerBound >= 1, source.range.upperBound.isFinite,
              source.range.contains(state.zoomFactor) else { return nil }
        let lower = Float(source.range.lowerBound * source.base)
        let upper = Float(source.range.upperBound * source.base)
        // AVCaptureSlider rejects a collapsed Float range, even when the
        // original Double bounds differ.
        guard lower.isFinite, upper.isFinite, lower > 0, lower < upper else { return nil }
        self.lens = lens
        base = source.base
        range = source.range
        displayed = lower...upper
        relativeOnly = source.relativeOnly
    }

    func allows(_ state: CameraState) -> Bool {
        state.canCapture && state.zoomRange == range && HardwareZoomScale(state) == self
    }

    func factor(for value: Float, state: CameraState) -> Double? {
        guard value.isFinite, displayed.contains(value), allows(state) else { return nil }
        // Recover exact physical endpoints even if the displayed scale rounded
        // to a neighboring Float. In particular, native zoom must be exactly 1.
        if value == displayed.lowerBound { return range.lowerBound }
        if value == displayed.upperBound { return range.upperBound }
        let factor = Double(value) / base
        return range.contains(factor) ? factor : nil
    }
}

/// Owned by CameraEngine. All methods run exclusively on the session queue.
/// Keep the iOS 18 SDK types out of stored properties on iOS 17.
final class PhotoHardwareControl {
    private var installed: AnyObject?

    func sync(_ engine: CameraEngine, queue: DispatchQueue) {
        guard #available(iOS 18.0, *) else { return }
        guard engine.wantsRunning, engine.state.isRunning, engine.session.isRunning,
              engine.session.supportsControls, let device = engine.input?.device,
              device.position == .back, !device.isVirtualDevice, device.isConnected,
              let scale = HardwareZoomScale(engine.state), scale.lens.id == device.uniqueID else {
            detach()
            engine.state.hardwareZoom = HardwareZoomStatus()
            return
        }
        if let current = installed as? ZoomSlider, current.scale == scale, current.isAttached {
            current.refresh()
            return
        }
        detach()
        engine.state.hardwareZoom = HardwareZoomStatus()
        guard engine.session.controlsDelegate == nil,
              engine.session.controls.count < engine.session.maxControlsCount else { return }
        let next = ZoomSlider(engine, scale: scale, queue: queue)
        if next.attach(queue: queue) { installed = next }
    }

    func detach() {
        if #available(iOS 18.0, *) { (installed as? ZoomSlider)?.detach() }
        installed = nil
    }
}

@available(iOS 18.0, *)
private final class ZoomSlider: NSObject, AVCaptureSessionControlsDelegate {
    let scale: HardwareZoomScale
    private weak var engine: CameraEngine?
    private let slider: AVCaptureSlider
    private var gesture: ZoomGesture?
    private var status = HardwareZoomStatus()

    init(_ engine: CameraEngine, scale: HardwareZoomScale, queue: DispatchQueue) {
        self.engine = engine
        self.scale = scale
        slider = AVCaptureSlider(scale.relativeOnly ? "当前镜头变焦" : "变焦",
                                 symbolName: "plus.magnifyingglass", in: scale.displayed)
        super.init()
        slider.localizedValueFormat = "%@×"
        slider.accessibilityIdentifier = "ViewFinder.photo.zoom"
        slider.setActionQueue(queue) { [weak self] value in self?.receive(value) }
        slider.value = Float(engine.state.displayZoomFactor)
    }

    var isAttached: Bool {
        guard let session = engine?.session else { return false }
        return session.controlsDelegate === self && session.controls.contains { $0 === slider }
    }

    func attach(queue: DispatchQueue) -> Bool {
        guard let session = engine?.session, session.canAddControl(slider) else { return false }
        session.setControlsDelegate(self, queue: queue)
        session.addControl(slider)
        status.isInstalled = true
        refresh()
        return true
    }

    func detach() {
        guard let engine else { return }
        self.engine = nil
        if let gesture { engine.cancelZoom(gesture) }
        gesture = nil
        let session = engine.session
        if session.controls.contains(where: { $0 === slider }) { session.removeControl(slider) }
        if session.controlsDelegate === self { session.setControlsDelegate(nil, queue: nil) }
        engine.state.hardwareZoom = HardwareZoomStatus()
    }

    private func acceptsInput(_ engine: CameraEngine) -> Bool {
        engine.wantsRunning && engine.session.isRunning && !engine.session.isInterrupted
            && engine.lockRecovery == .normal && !engine.rotationPending
            && engine.pendingPhotos.isEmpty && engine.recordingID == nil
            && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            && engine.input?.device.uniqueID == scale.lens.id && scale.allows(engine.state)
    }

    func refresh() {
        guard let engine else { return }
        status.isEnabled = acceptsInput(engine)
        if !status.isEnabled, let gesture { engine.cancelZoom(gesture) }
        if !status.isEnabled || gesture?.isFinished == true { gesture = nil }
        if slider.isEnabled != status.isEnabled { slider.isEnabled = status.isEnabled }
        // Avoid overwriting a newer user gesture with an earlier coalesced write.
        let value = Float(engine.state.displayZoomFactor)
        if gesture == nil, scale.displayed.contains(value), slider.value != value { slider.value = value }
        engine.state.hardwareZoom = status
    }

    private func receive(_ value: Float) {
        guard let engine, isAttached, status.isEnabled, status.isActive, acceptsInput(engine),
              let factor = scale.factor(for: value, state: engine.state) else {
            refresh()
            return
        }
        if gesture?.isFinished != false {
            guard value != Float(engine.state.displayZoomFactor) else { return }
            gesture = ZoomGesture(state: engine.state)
        }
        guard let gesture else { refresh(); return }
        // Same bounded, version-checked write path as pinch. No direct device
        // writes, lens changes, format substitutions or lock resets here.
        engine.enqueueZoom(gesture, factor: factor)
    }

    private func update(_ session: AVCaptureSession, active: Bool, fullscreen: Bool) {
        guard let engine, engine.session === session, isAttached else { return }
        status.isActive = active
        status.isFullscreen = active && fullscreen
        refresh()
        engine.publish(engine.state)
    }

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        update(session, active: true, fullscreen: false)
    }

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {
        update(session, active: true, fullscreen: true)
    }

    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {
        update(session, active: status.isActive, fullscreen: false)
    }

    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        update(session, active: false, fullscreen: false)
    }
}
