import Foundation

/// One gesture owns one immutable starting scale. UI and control callbacks only
/// exchange a single pending sample with the camera queue, never the camera itself.
final class ZoomGesture: @unchecked Sendable {
    struct Sample {
        let factor: Double
        let ended: Bool
        let hardware: Bool
        let serial: UInt64
    }

    let configurationID: UInt64
    let lens: CameraLens
    let startFactor: Double
    let range: ClosedRange<Double>
    private let format: PhotoFormat
    private let size: PhotoSize?
    private let lock = NSLock()
    private var pending: Sample?
    private var serial: UInt64 = 0
    private var terminal = false
    private var closed = false
    private var timeout: DispatchWorkItem?

    init?(state: CameraState) {
        guard let lens = state.lens, let range = state.zoomRange,
              state.canCapture, range.contains(state.zoomFactor) else { return nil }
        configurationID = state.configurationID
        self.lens = lens
        self.range = range
        startFactor = state.zoomFactor
        format = state.photoFormat
        size = state.photoSize
    }

    var isFinished: Bool { lock.withLock { closed } }

    func target(by scale: Double) -> Double? {
        let value = startFactor * scale
        guard scale > 0, value.isFinite else { return nil }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    func matches(_ state: CameraState, continuing: Bool) -> Bool {
        let version = continuing ? configurationID &+ 1 : configurationID
        return !isFinished && state.configurationID == version && state.lens == lens
            && state.canCapture && state.zoomRange == range && state.photoFormat == format && state.photoSize == size
    }

    // Only an empty -> nonempty transition needs a camera-queue job. Once a
    // terminal value arrives it wins over any pending intermediate value.
    func offer(_ factor: Double, hardware: Bool, ended: Bool) -> Bool {
        lock.withLock {
            guard !closed, !terminal, range.contains(factor) else { return false }
            let needsJob = pending == nil
            serial &+= 1
            terminal = ended
            pending = Sample(factor: factor, ended: ended, hardware: hardware, serial: serial)
            return needsJob
        }
    }

    func take() -> Sample? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }

    @discardableResult
    func close(unlessEnding: Bool = false, ifLatest: UInt64? = nil) -> Bool {
        lock.withLock {
            guard !closed, !(unlessEnding && terminal), ifLatest == nil || serial == ifLatest else { return false }
            closed = true
            pending = nil
            timeout?.cancel()
            timeout = nil
            return true
        }
    }

    // AVCaptureSlider provides values without a per-swipe end callback.
    func endIfIdle(after sample: Sample, engine: CameraEngine) {
        let item = DispatchWorkItem { [weak self, weak engine] in
            engine?.perform { engine in
                guard let self, self.close(ifLatest: sample.serial) else { return }
                if engine.activeZoom === self { engine.finishZoom() }
            }
        }
        lock.withLock {
            guard !closed, serial == sample.serial else { return }
            timeout?.cancel()
            timeout = item
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(200), execute: item)
        }
    }
}

extension CameraEngine {
    func enqueueZoom(_ gesture: ZoomGesture, scale: Double, ended: Bool = false) {
        guard let factor = gesture.target(by: scale) else {
            if ended { cancelZoom(gesture) }
            return
        }
        if gesture.offer(factor, hardware: false, ended: ended) { drainZoom(gesture) }
    }

    func enqueueZoom(_ gesture: ZoomGesture, factor: Double, ended: Bool = false) {
        guard gesture.range.contains(factor) else {
            if ended { cancelZoom(gesture) }
            return
        }
        if gesture.offer(factor, hardware: true, ended: ended) { drainZoom(gesture) }
    }

    private func drainZoom(_ gesture: ZoomGesture) {
        perform { engine in
            guard let sample = gesture.take() else { return }
            var finish = sample.ended
            defer {
                if finish {
                    gesture.close()
                    if engine.activeZoom === gesture { engine.finishZoom() }
                } else if sample.hardware {
                    gesture.endIfIdle(after: sample, engine: engine)
                }
            }
            guard gesture.matches(engine.state, continuing: engine.activeZoom === gesture) else {
                finish = true
                return
            }
            do {
                try engine.zoom(to: sample.factor, lens: gesture.lens, version: engine.state.configurationID,
                                gesture: gesture)
            } catch {
                finish = true
                if !gesture.isFinished || !engine.state.isRunning { throw error }
            }
        }
    }

    func cancelZoom(_ gesture: ZoomGesture) {
        guard gesture.close(unlessEnding: true) else { return }
        perform { engine in
            if engine.activeZoom === gesture { engine.finishZoom() }
        }
    }

    // Session queue only. The first change invalidates pre-gesture samples;
    // analysis stays suspended until the final readback or a shutter press.
    func finishZoom() {
        guard let gesture = activeZoom else { return }
        gesture.close()
        activeZoom = nil
        enableFrames()
    }
}
