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
        size = image.size
        aperture = image.aperture
        if case .region = selection { return }
        job = MaskJob(image, selection: selection, segmenter: segmenter)
    }

    #if DEBUG
    var maskReady: Bool { job?.poll().done == true }
    #endif

    func expire() -> SubjectObservation {
        failed = true
        first = nil
        job = nil
        request = nil
        identity = nil
        return SubjectObservation(lost: true)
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

    func update(_ image: SubjectImage) -> SubjectObservation {
        guard !failed, image.size == size, image.aperture == aperture else { return expire() }
        let time = image.time
        if let first {
            guard SubjectIdentity.current(first.time, at: time) else { return expire() }
            let box: CGRect
            var mask: SubjectSegmentation?
            if case .region(let rect) = selection { box = rect }
            else {
                guard let status = job?.poll(), status.done else { return SubjectObservation() }
                guard let result = status.result else { return expire() }
                mask = result
                box = result.box
            }
            self.first = nil
            job = nil
            guard box.contains(selection.center), let original = first.patch(in: box),
                  original.matches(original, recovery: true), startTracking(box, on: first) else { return expire() }
            identity = SubjectIdentity(original: original, box: box, time: first.time)
            base = box
            bind(mask, box: box)
            lastDetection = first.time
        }

        guard var subject = identity, time > subject.time,
              SubjectIdentity.current(subject.time, at: time) else { return expire() }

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
                   let evidence = pending.input.patch(in: mask.box),
                   subject.original.matches(evidence, recovery: true),
                   SubjectIdentity.overlaps(mask.box, subject.box, minimum: 0.7),
                   mask.box.contains(seed),
                   corrected.accept(mask.box, patch: image.patch(in: mask.box), confidence: 1,
                                  at: time, redetected: true),
                   startTracking(mask.box, on: image) {
                    bind(mask, box: mask.box)
                    identity = corrected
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
                    if stationary || subject.accept(next, patch: image.patch(in: next), confidence: object.confidence,
                                      at: time, redetected: false) {
                        request.inputObservation = object
                        identity = subject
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
        subject.hide()
        identity = subject
        request = nil
        guard allowRecovery, method != nil else { return expire() }
        if job == nil {
            job = MaskJob(image, selection: prompts(in: subject.box), segmenter: segmenter)
        }
        return SubjectObservation(recovering: true)
    }
}
