import Foundation
import Vision

enum SubjectSelection {
    case tap(CGPoint)
    case region(CGRect)
    case refine(seed: CGPoint, include: [CGPoint], exclude: [CGPoint])

    /// Preserve all corrections in subject-relative coordinates when the subject moves.
    func projected(from base: CGRect, to box: CGRect) -> Self {
        func move(_ p: CGPoint) -> CGPoint {
            CGPoint(x: box.minX + (p.x - base.minX) / base.width * box.width,
                    y: box.minY + (p.y - base.minY) / base.height * box.height)
        }
        switch self {
        case .tap(let p): return .tap(move(p))
        case .region: return .region(box)
        case let .refine(seed, include, exclude):
            return .refine(seed: move(seed), include: include.map(move), exclude: exclude.map(move))
        }
    }

    var center: CGPoint {
        switch self {
        case .tap(let p), .refine(let p, _, _): p
        case .region(let r): CGPoint(x: r.midX, y: r.midY)
        }
    }
}

struct SubjectObservation {
    var box: CGRect?
    var anchor: CGPoint?
    var contour: [CGPoint] = []
    var method: SubjectSegmentation.Method?
    var prompts: SubjectSelection?
    var lost = false
    var recovering = false
    var partial = false
    var usesLocalFeatures = false
    var failureReason: String?
}

protocol SubjectMaskProvider: Sendable {
    func mask(_ image: SubjectImage, seed: CGPoint, include: [CGPoint], exclude: [CGPoint]) async -> SubjectSegmentation?
}

extension SubjectSegmenter: SubjectMaskProvider {
    func mask(_ image: SubjectImage, seed: CGPoint, include: [CGPoint], exclude: [CGPoint]) async -> SubjectSegmentation? {
        await segment(image.pixels, seed: seed, include: include, exclude: exclude)
    }
}

/// One asynchronous job, owned by exactly one tracker and one configuration.
/// The frame queue polls completed work. Neither Vision segmentation nor a
/// callback from a discarded selection can block capture or publish a frame.
private final class MaskJob: @unchecked Sendable {
    let input: SubjectImage
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var output: SubjectSegmentation?
    private var finished = false

    init(_ input: SubjectImage, selection: SubjectSelection, segmenter: any SubjectMaskProvider) {
        self.input = input
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var include: [CGPoint] = [], exclude: [CGPoint] = []
            if case let .refine(_, positive, negative) = selection {
                include = positive
                exclude = negative
            }
            let mask = await segmenter.mask(input, seed: selection.center, include: include, exclude: exclude)
            if !Task.isCancelled { self?.finish(mask) }
        }
    }

    deinit { task?.cancel() }

    private func finish(_ result: SubjectSegmentation?) {
        lock.withLock { output = result; finished = true }
    }

    func poll() -> (done: Bool, result: SubjectSegmentation?) {
        lock.withLock { (finished, output) }
    }
}

/// Access only from the serial analysis queue. A new tap or capture version
/// creates a separate tracker. There is no transfer of identity between them.
final class SubjectTracker {
    static let localSegmenter = SubjectSegmenter()
    private let segmenter: any SubjectMaskProvider
    private let allowRecovery: Bool
    private var first: SubjectImage?
    private let selection: SubjectSelection
    private var identity: SubjectIdentity?
    private var features: SubjectFeatures?
    private var verified: CGRect?
    private var reentry: CGRect?
    private var lastSample: TimeInterval
    private var lastVisible: TimeInterval?
    private var recovering = false
    private var localFallback = false
    private var failure: String?
    private var job: MaskJob?
    private var sequence = VNSequenceRequestHandler()
    private var request: VNTrackObjectRequest?
    private var lastDetection = -Double.infinity
    private var method: SubjectSegmentation.Method?
    private var base = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var contour = [CGPoint]()
    private let size: CGSize
    private let aperture: CGRect
    private(set) var failed = false

    init(_ selection: SubjectSelection, image: SubjectImage, allowRecovery: Bool = false,
         segmenter: any SubjectMaskProvider = SubjectTracker.localSegmenter) {
        self.segmenter = segmenter
        self.allowRecovery = allowRecovery
        self.selection = selection
        first = image
        lastSample = image.time
        size = image.size
        aperture = image.aperture
        if case .region = selection { return }
        job = MaskJob(image, selection: selection, segmenter: segmenter)
    }

    #if DEBUG
    var maskReady: Bool { job?.poll().done == true }
    #endif

    func expire(_ reason: String = "缺少可用取景帧") -> SubjectObservation {
        if !failed { failure = reason }
        failed = true
        first = nil
        job = nil
        request = nil
        identity = nil
        features = nil
        reentry = nil
        verified = nil
        return SubjectObservation(lost: true, failureReason: failure)
    }

    private func startTracking(_ box: CGRect, on image: SubjectImage) -> Bool {
        let observed = VNDetectedObjectObservation(boundingBox: FrameAnalyzer.flip(box))
        let nextSequence = VNSequenceRequestHandler()
        let tracker = VNTrackObjectRequest(detectedObjectObservation: observed)
        tracker.trackingLevel = .accurate
        do {
            try nextSequence.perform([tracker], on: image.pixels)
            guard let object = tracker.results?.first as? VNDetectedObjectObservation,
                  object.confidence >= 0.7,
                  SubjectIdentity.overlaps(box, FrameAnalyzer.flip(object.boundingBox), minimum: 0.7) else { return false }
            tracker.inputObservation = object
            sequence = nextSequence
            request = tracker
            return true
        } catch { return false }
    }

    private func prompts(in box: CGRect) -> SubjectSelection {
        selection.projected(from: base, to: box)
    }

    private func bind(_ mask: SubjectSegmentation?, box: CGRect) {
        method = mask?.method
        contour = (mask?.contour ?? []).map {
            CGPoint(x: ($0.x - box.minX) / box.width, y: ($0.y - box.minY) / box.height)
        }
    }

    private func observed(_ box: CGRect) -> SubjectObservation {
        let line = contour.map { CGPoint(x: box.minX + $0.x * box.width, y: box.minY + $0.y * box.height) }
        let points = prompts(in: box)
        return SubjectObservation(box: box, anchor: points.center, contour: line, method: method, prompts: points)
    }

    private func waitForReentry(_ reason: String) -> SubjectObservation {
        reentry = nil
        request = nil
        guard allowRecovery, lastVisible != nil else { return expire(reason) }
        recovering = true
        return SubjectObservation(recovering: true, usesLocalFeatures: localFallback, failureReason: reason)
    }

    private func localFeatures(in first: SubjectImage) -> SubjectFeatures? {
        guard !localFallback, case .tap(let point) = selection,
              let local = SubjectFeatures.local(first, at: point) else { return nil }
        features = local
        request = nil
        identity = nil
        base = local.box
        bind(nil, box: local.box)
        localFallback = true
        return local
    }

    private func follow(_ features: SubjectFeatures, on image: SubjectImage,
                        reference: SubjectImage? = nil) -> SubjectObservation {
        guard let bounds = image.cleanBounds else { return expire("取景范围无效") }
        if let lastVisible, image.time - lastVisible > 0.8 { return expire("主体重识别超时") }
        let previous = verified ?? features.box
        var proposal: CGRect?
        if let request {
            do {
                try sequence.perform([request], on: image.pixels)
                if let object = request.results?.first as? VNDetectedObjectObservation, object.confidence >= 0.7 {
                    proposal = FrameAnalyzer.flip(object.boundingBox)
                    request.inputObservation = object
                }
            } catch { self.request = nil }
        }
        // Vision is only a candidate. No tracker can advance a box without
        // independently matching the visible part of the original descriptor.
        switch features.search(image, from: previous, strict: recovering, proposal: proposal) {
        case .ambiguous:
            return waitForReentry("存在多个相似目标")
        case .missing:
            if let reference, let local = localFeatures(in: reference) { return follow(local, on: image) }
            return waitForReentry("可见纹理不足或主体不匹配")
        case .match(let full):
            let clipped = full.intersection(bounds)
            guard clipped.contains(features.anchor(in: full)) else {
                return waitForReentry("主体锚点已出画")
            }
            if recovering {
                guard let confirmation = reentry,
                      SubjectIdentity.overlaps(confirmation, full, minimum: 0.7) else {
                    reentry = full
                    return SubjectObservation(recovering: true, usesLocalFeatures: localFallback,
                                              failureReason: "等待第二帧确认主体")
                }
            }
            recovering = false
            reentry = nil
            lastVisible = image.time
            verified = full
            var result = observed(full)
            result.usesLocalFeatures = localFallback
            if !bounds.contains(full) {
                result.box = clipped
                result.contour = []
                result.partial = true
                request = nil
            } else if let proposal, !SubjectIdentity.overlaps(full, proposal, minimum: 0.75) {
                request = nil
            }
            return result
        }
    }

    private func begin(_ first: SubjectImage, box: CGRect, mask: SubjectSegmentation?) -> String? {
        guard first.cleanBounds?.contains(box) == true, box.contains(selection.center) else { return "主体框超出取景范围" }
        if let descriptor = SubjectFeatures(first, box: box, anchor: selection.center) {
            features = descriptor
            _ = startTracking(box, on: first)
        } else {
            // A single edge can support close-range Vision tracking, but an
            // untextured center within a broad region cannot identify it.
            guard box.width * box.height < 0.15, let original = first.patch(in: box),
                  original.matches(original, recovery: true) else { return "主体附近缺少可辨纹理" }
            guard startTracking(box, on: first) else { return "Vision 首帧跟踪不可靠" }
            identity = SubjectIdentity(original: original, box: box, time: first.time)
        }
        base = box
        bind(mask, box: box)
        return nil
    }

    func update(_ image: SubjectImage) -> SubjectObservation {
        guard !failed, image.size == size, image.aperture == aperture else { return expire("取景尺寸或孔径变化") }
        let time = image.time
        guard time > lastSample, SubjectIdentity.current(lastSample, at: time) else { return expire("帧重复或超过 200ms") }
        lastSample = time
        let reference = first
        if let first {
            guard SubjectIdentity.current(first.time, at: time) else { return expire("首帧识别超过 200ms") }
            if case .region(let rect) = selection {
                if let reason = begin(first, box: rect, mask: nil) { return expire(reason) }
            } else {
                let status = job?.poll()
                // Give a fast mask a chance; reserve time to verify a tap
                // locally before the original frame's 200 ms deadline.
                if status?.done != true, time - first.time < 0.065 {
                    return SubjectObservation(failureReason: "等待首帧分割")
                }
                var reason: String? = status?.result == nil ? "分割未确认主体" : "分割范围过大"
                if let mask = status?.result, mask.box.width * mask.box.height <= 0.68 {
                    reason = begin(first, box: mask.box, mask: mask)
                }
                if let reason, localFeatures(in: first) == nil {
                    if status?.done != true { return SubjectObservation(failureReason: "等待首帧分割") }
                    if case .tap = selection { return expire(reason + "，缺少可靠局部纹理") }
                    return expire(reason)
                }
            }
            self.first = nil
            job = nil
            lastDetection = first.time
        }
        if let features { return follow(features, on: image, reference: reference) }

        guard var subject = identity, time > subject.time,
              SubjectIdentity.current(subject.time, at: time) else { return expire("Vision 主体跟踪超过 200ms") }

        // Only accept fresh, independently confirmed segmentations. A result
        // from before an occlusion cannot be used to recover after it.
        if let pending = job {
            let status = pending.poll()
            if !SubjectIdentity.current(pending.input.time, at: time) { job = nil }
            else if status.done {
                job = nil
                var corrected = subject
                let seed = prompts(in: subject.box).center
                if let mask = status.result,
                   (!subject.hidden || pending.input.time > subject.time),
                   image.cleanBounds?.contains(mask.box) == true,
                   let evidence = pending.input.patch(in: mask.box),
                   subject.original.matches(evidence, recovery: true),
                   SubjectIdentity.overlaps(mask.box, subject.box, minimum: 0.7),
                   mask.box.contains(seed),
                   corrected.accept(mask.box, patch: image.patch(in: mask.box), confidence: 1,
                                  at: time, redetected: true),
                   startTracking(mask.box, on: image) {
                    bind(mask, box: mask.box)
                    identity = corrected
                    lastVisible = time
                    return observed(corrected.box)
                }
            }
        }

        if !subject.hidden, let request {
            do {
                try sequence.perform([request], on: image.pixels)
                if let object = request.results?.first as? VNDetectedObjectObservation {
                    let next = FrameAnalyzer.flip(object.boundingBox)
                    let stationary = subject.confirmStationary(proposal: next, confidence: object.confidence,
                                                               patch: image.patch(in: subject.box), at: time)
                    if stationary || (image.cleanBounds?.contains(next) == true &&
                        subject.accept(next, patch: image.patch(in: next), confidence: object.confidence,
                                       at: time, redetected: false)) {
                        request.inputObservation = object
                        identity = subject
                        lastVisible = time
                        if method != nil, job == nil, time - lastDetection >= 0.55 {
                            job = MaskJob(image, selection: prompts(in: subject.box), segmenter: segmenter)
                            lastDetection = time
                        }
                        return observed(subject.box)
                    }
                }
            } catch { /* Revoke this frame and try a fresh observation below. */ }
        }
        if identity?.hidden == false { job = nil }
        if let reference, let local = localFeatures(in: reference) { return follow(local, on: image) }
        subject.hide()
        identity = subject
        request = nil
        guard allowRecovery, method != nil, lastVisible != nil else { return expire("Vision 跟踪或原始纹理核验失败") }
        if job == nil {
            job = MaskJob(image, selection: prompts(in: subject.box), segmenter: segmenter)
        }
        return SubjectObservation(recovering: true)
    }
}
