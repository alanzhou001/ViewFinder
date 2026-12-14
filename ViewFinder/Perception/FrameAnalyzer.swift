import AVFoundation
import CoreImage
import Vision

struct FrameSample {
    let time: TimeInterval
    let size: CGSize
    var rect: CGRect?
    let lost: Bool
    let light: LumaMetrics
    let zebra: [CGRect]
    let thumbnail: CGImage?
    var aperture: CGRect?
    var intrinsics: FrameIntrinsics?
    var reference: SubjectImage?
    var observation: SubjectObservation?

    func mapping(viewport: CGSize, mirrored: Bool) -> PreviewMapping? {
        guard let aperture else { return nil }
        return PreviewMapping(source: size, viewport: viewport, mirrored: mirrored, aperture: aperture)
    }

    #if DEBUG
    var landscape: SceneCue? = nil
    var sceneBinding: SceneRequest?
    #endif

    static var now: TimeInterval { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    func fresh(at now: TimeInterval) -> Bool {
        time.isFinite && time <= now && now - time <= 0.2
    }
}

struct SignalMeter {
    private var counts = [Int](repeating: 0, count: 48)
    private var white = 0, black = 0, total = 0, n = 0

    mutating func record(blue: UInt8, green: UInt8, red: UInt8) -> Bool {
        let level = (19 * Int(blue) + 183 * Int(green) + 54 * Int(red)) >> 8
        counts[level * counts.count / 256] += 1
        total += level
        n += 1
        if level <= 8 { black += 1 }
        if level >= 248 { white += 1; return true }
        return false
    }

    var metrics: LumaMetrics {
        let divisor = Double(max(n, 1)), peak = Double(max(counts.max() ?? 0, 1))
        return LumaMetrics(histogram: counts.map { Double($0) / peak },
                           average: Double(total) / (255 * divisor),
                           nearWhite: Double(white) / divisor, nearBlack: Double(black) / divisor,
                           faceAverage: nil)
    }
}

struct TrackContinuity {
    private(set) var rect: CGRect?
    private var last: TimeInterval?

    init(seed: CGPoint?, sampledAt: TimeInterval? = nil) {
        last = sampledAt
        guard let seed, (0...1).contains(seed.x), (0...1).contains(seed.y) else { return }
        rect = CGRect(x: max(0, min(0.86, seed.x - 0.07)), y: max(0, min(0.86, seed.y - 0.07)),
                      width: 0.14, height: 0.14)
    }

    mutating func advance(to next: CGRect, confidence: Float, time: TimeInterval) -> Bool {
        guard let rect, confidence >= 0.65, time.isFinite,
              last.map({ time > $0 && time - $0 <= 0.2 }) ?? true,
              !next.isEmpty, CGRect(x: 0, y: 0, width: 1, height: 1).contains(next),
              (0.6...1.6).contains(next.width / rect.width), (0.6...1.6).contains(next.height / rect.height),
              next.intersects(rect) else {
            self.rect = nil
            return false
        }
        last = time
        self.rect = next
        return true
    }
}

/// One instance per subject and configuration, called only on CameraEngine's serial frame queue.
final class FrameAnalyzer {
    // The UI can revoke work, but only the frame queue mutates Vision state.
    private let control = NSLock()
    private var cancelled = false
    func cancelSelection() { control.withLock { cancelled = true } }

    #if DEBUG
    private var requested: SceneRequest?
    private var bound: SceneRequest?
    var sceneRequest: SceneRequest? {
        get { control.withLock { requested } }
        set { control.withLock { requested = newValue } }
    }
    private var gate = SceneGate()
    #endif
    private let sequence = VNSequenceRequestHandler()
    private var tracking: VNTrackObjectRequest?
    private var continuity: TrackContinuity
    private let selected: Bool
    private let photo: Bool
    private let subjectTracker: SubjectTracker?
    private var lastFrame = -1.0, lastLight = -1.0, lastImage = -1.0
    private var cached = SignalMeter().metrics
    private var stripes: [CGRect] = []
    private lazy var context = CIContext(options: [.cacheIntermediates: false])

    init(photo: Bool, selection: SubjectSelection?, reference: SubjectImage?, sampledAt: TimeInterval?,
         allowRecovery: Bool = false) {
        self.photo = photo
        selected = selection != nil
        if photo, let selection, let reference {
            subjectTracker = SubjectTracker(selection, image: reference, allowRecovery: allowRecovery)
        } else { subjectTracker = nil }
        // The legacy seed tracker is retained only for the existing video flow.
        continuity = TrackContinuity(seed: photo ? nil : selection?.center, sampledAt: sampledAt)
        if let box = continuity.rect {
            let request = VNTrackObjectRequest(detectedObjectObservation: .init(boundingBox: Self.flip(box)))
            request.trackingLevel = .fast
            tracking = request
        }
    }

    static func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    func analyze(_ sample: CMSampleBuffer, thumbnails: Bool, zebra: Bool) -> FrameSample? {
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        guard time.isFinite, time - lastFrame >= (tracking != nil || subjectTracker?.failed == false ? 0.045 : 0.09),
              FrameSample.now - time <= 0.2, let buffer = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        lastFrame = time
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard w > 0, h > 0 else { return nil }
        let aperture = FrameIntrinsics.aperture(sample)
        var reference: SubjectImage?
        var observation: SubjectObservation?
        if photo, let aperture {
            reference = SubjectImage(buffer, time: time, aperture: aperture)
        }
        if control.withLock({ cancelled }) {
            if subjectTracker?.failed == false { _ = subjectTracker?.expire() }
            tracking = nil
        } else if let subjectTracker {
            observation = reference.map(subjectTracker.update) ?? subjectTracker.expire()
        }
        if let tracking {
            do {
                try sequence.perform([tracking], on: buffer)
                if let object = tracking.results?.first as? VNDetectedObjectObservation,
                   continuity.advance(to: Self.flip(object.boundingBox), confidence: object.confidence, time: time) {
                    tracking.inputObservation = object
                } else { self.tracking = nil }
            } catch { self.tracking = nil }
        }
        if time - lastLight >= 0.09 {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let pitch = CVPixelBufferGetBytesPerRow(buffer)
            var meter = SignalMeter()
            let dx = max(1, w / 72), dy = max(1, h / 72)
            stripes.removeAll(keepingCapacity: true)
            for y in stride(from: 0, to: h, by: dy) {
                let row = base.advanced(by: y * pitch).assumingMemoryBound(to: UInt8.self)
                for x in stride(from: 0, to: w, by: dx) {
                    let i = x * 4
                    if meter.record(blue: row[i], green: row[i + 1], red: row[i + 2]), zebra {
                        stripes.append(CGRect(x: CGFloat(x) / CGFloat(w), y: CGFloat(y) / CGFloat(h),
                                              width: CGFloat(dx) / CGFloat(w), height: CGFloat(dy) / CGFloat(h)))
                    }
                }
            }
            cached = meter.metrics
            lastLight = time
        }
        var thumbnail: CGImage?
        if thumbnails, tracking != nil || observation?.box != nil, time - lastImage >= 0.45 {
            let scale = min(1, 360 / CGFloat(max(w, h)))
            let image = CIImage(cvPixelBuffer: buffer).transformed(by: .init(scaleX: scale, y: scale))
            thumbnail = context.createCGImage(image, from: image.extent.integral)
            lastImage = time
        }
        var result = FrameSample(time: time, size: CGSize(width: w, height: h),
                           rect: photo ? observation?.box : (tracking == nil ? nil : continuity.rect),
                           lost: selected && (photo ? (observation?.lost ?? true) : tracking == nil),
                           light: cached, zebra: zebra ? stripes : [], thumbnail: thumbnail)
        result.reference = reference
        result.observation = observation
        result.aperture = aperture
        #if DEBUG
        let request = sceneRequest
        if bound != request || aperture == nil {
            gate = SceneGate()
            bound = request
        }
        if let sceneRequest = request, let aperture {
            result.sceneBinding = request
            result.landscape = gate.accept(sceneRequest.analyze(buffer, aperture: aperture), time: time)
        }
        #endif
        return result
    }
}
