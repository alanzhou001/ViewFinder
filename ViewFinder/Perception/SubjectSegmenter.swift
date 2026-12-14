import CoreVideo
import Vision

/// Coordinates refer to the full upright, unmirrored image, with (0, 0) at top left.
struct SubjectSegmentation: Equatable, Sendable {
    enum Method: Equatable, Sendable { case iterative, foreground }

    let method: Method
    let box: CGRect
    /// Clockwise outer boundary. Close the path when drawing. May be empty for complex masks.
    let contour: [CGPoint]
}

/// Reuse across selections. The caller keeps the downscaled BGRA frame read-only until return.
actor SubjectSegmenter {
    private var busy = false
    private var waiting: CheckedContinuation<Bool, Never>?

    // At most one running operation and one pending selection. A rapid re-tap
    // supersedes older pending work without starting another Vision pipeline.
    private func acquire() async -> Bool {
        if !busy { busy = true; return true }
        return await withCheckedContinuation { continuation in
            waiting?.resume(returning: false)
            waiting = continuation
        }
    }

    private func release() {
        if let waiting {
            self.waiting = nil
            waiting.resume(returning: true)
        } else { busy = false }
    }

    func segment(_ buffer: CVPixelBuffer, seed: CGPoint, include: [CGPoint] = [],
                 exclude: [CGPoint] = []) async -> SubjectSegmentation? {
        guard !Task.isCancelled,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              let prompts = SubjectPrompts(seed: seed, include: include, exclude: exclude) else { return nil }
        guard await acquire() else { return nil }
        defer { release() }
        guard !Task.isCancelled else { return nil }
        if #available(iOS 27.0, *),
           let selection = try? await Self.iterative(buffer, prompts) {
            return Task.isCancelled ? nil : selection
        }
        guard !Task.isCancelled else { return nil }
        let selection = await Self.foreground(buffer, prompts)
        return Task.isCancelled ? nil : selection
    }

    @available(iOS 27.0, *)
    private static func iterative(_ buffer: CVPixelBuffer, _ prompts: SubjectPrompts) async throws -> SubjectSegmentation? {
        let request = GenerateIterativeSegmentationRequest(seedPoint: SubjectPrompts.visionPoint(prompts.seed))
        request.qualityLevel = .balanced
        guard await request.assetStatus == .ready, !Task.isCancelled else { return nil }
        for point in prompts.include { try request.addIncludedPoint(SubjectPrompts.visionPoint(point)) }
        for point in prompts.exclude { try request.addExcludedPoint(SubjectPrompts.visionPoint(point)) }
        guard let observation = try await request.perform(on: buffer, orientation: .up),
              !Task.isCancelled else { return nil }
        return observation.pixelBuffer.withUnsafeBuffer { prompts.selection(from: $0) }
    }

    /// Keep the synchronous Vision call off the actor so a newer tap can replace waiting work.
    private static func foreground(_ buffer: CVPixelBuffer, _ prompts: SubjectPrompts) async -> SubjectSegmentation? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up)
        do {
            try handler.perform([request])
            guard !Task.isCancelled, let observation = request.results?.first else { return nil }
            return prompts.selection(from: observation.instanceMask, instances: observation.allInstances)
        } catch {
            return nil
        }
    }
}

struct SubjectPrompts: Sendable {
    let seed: CGPoint
    let include: [CGPoint]
    let exclude: [CGPoint]

    init?(seed: CGPoint, include: [CGPoint] = [], exclude: [CGPoint] = []) {
        func valid(_ p: CGPoint) -> Bool { (0...1).contains(p.x) && (0...1).contains(p.y) }
        guard valid(seed), include.allSatisfy(valid), exclude.allSatisfy(valid),
              !exclude.contains(seed) else { return nil }
        self.seed = seed
        self.include = include
        self.exclude = exclude
    }

    /// Only Vision prompts use a lower-left origin. Mask memory already starts at the top.
    @available(iOS 27.0, *)
    static func visionPoint(_ point: CGPoint) -> NormalizedPoint {
        NormalizedPoint(normalizedPoint: point).verticallyFlipped()
    }

    /// With instance IDs the mask stores labels. Otherwise it stores foreground probabilities.
    func selection(from mask: CVPixelBuffer, instances: IndexSet? = nil) -> SubjectSegmentation? {
        let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask)
        let pitch = CVPixelBufferGetBytesPerRow(mask), format = CVPixelBufferGetPixelFormatType(mask)
        guard w > 1, h > 1, w <= 2_097_152 / h, !CVPixelBufferIsPlanar(mask), !Task.isCancelled,
              CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        func index(_ p: CGPoint) -> Int {
            let x = min(w - 1, Int(p.x * CGFloat(w)))
            let y = min(h - 1, Int(p.y * CGFloat(h)))
            return y * w + x
        }
        let root = index(seed)
        let matches: (Int, Int) -> Bool
        switch format {
        case kCVPixelFormatType_OneComponent8 where pitch >= w:
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            if let instances {
                let id = bytes[(root / w) * pitch + root % w]
                guard id != 0, instances.contains(Int(id)) else { return nil }
                matches = { x, y in bytes[y * pitch + x] == id }
            } else {
                matches = { x, y in bytes[y * pitch + x] >= 128 }
            }
        case kCVPixelFormatType_OneComponent16Half where instances == nil && pitch >= 2 * w:
            matches = { x, y in
                let value = base.loadUnaligned(fromByteOffset: y * pitch + 2 * x, as: Float16.self)
                return (0.5...1).contains(value)
            }
        case kCVPixelFormatType_OneComponent32Float where instances == nil && pitch >= 4 * w:
            matches = { x, y in
                let value = base.loadUnaligned(fromByteOffset: y * pitch + 4 * x, as: Float.self)
                return (0.5...1).contains(value)
            }
        default:
            return nil
        }

        // Four-connected flood fill. Never snap a background tap to a nearby subject or
        // combine different islands even when Vision assigns them the same instance ID.
        guard matches(root % w, root / w) else { return nil }
        var visited = [UInt8](repeating: 0, count: w * h)
        var pending = [Int32(root)]
        visited[root] = 1
        var left = w, top = h, right = 0, bottom = 0, first = root, count = 0
        func visit(_ i: Int, _ x: Int, _ y: Int) {
            guard visited[i] == 0, matches(x, y) else { return }
            visited[i] = 1
            pending.append(Int32(i))
        }
        while let next = pending.popLast() {
            let i = Int(next), x = i % w, y = i / w
            count += 1
            if count % 4096 == 0 && Task.isCancelled { return nil }
            first = min(first, i)
            left = min(left, x)
            top = min(top, y)
            right = max(right, x)
            bottom = max(bottom, y)
            if x > 0 { visit(i - 1, x - 1, y) }
            if x + 1 < w { visit(i + 1, x + 1, y) }
            if y > 0 { visit(i - w, x, y - 1) }
            if y + 1 < h { visit(i + w, x, y + 1) }
        }
        guard count >= 4, count < w * h, left < right, top < bottom,
              include.allSatisfy({ visited[index($0)] == 1 }),
              exclude.allSatisfy({ visited[index($0)] == 0 }) else { return nil }
        let box = CGRect(x: CGFloat(left) / CGFloat(w), y: CGFloat(top) / CGFloat(h),
                         width: CGFloat(right - left + 1) / CGFloat(w),
                         height: CGFloat(bottom - top + 1) / CGFloat(h))
        return SubjectSegmentation(method: instances == nil ? .iterative : .foreground, box: box,
                                   contour: Self.boundary(visited, width: w, height: h, first: first))
    }

    /// Follow exposed pixel edges with the selected component to the right. A tight turn
    /// at diagonal contacts keeps the trace on the seeded island. Retain at most 128 corners.
    private static func boundary(_ pixels: [UInt8], width w: Int, height h: Int, first: Int) -> [CGPoint] {
        let dx = [1, 0, -1, 0], dy = [0, 1, 0, -1]
        let startX = first % w, startY = first / w
        var x = startX, y = startY, direction = 0
        func onRight(_ d: Int) -> Bool {
            let column = x - (d == 1 || d == 2 ? 1 : 0)
            let row = y - (d == 2 || d == 3 ? 1 : 0)
            return (0..<w).contains(column) && (0..<h).contains(row) && pixels[row * w + column] == 1
        }
        var corners = [CGPoint(x: CGFloat(x) / CGFloat(w), y: CGFloat(y) / CGFloat(h))]
        var turns = 0, step = 1
        for _ in 0..<65_536 {
            x += dx[direction]
            y += dy[direction]
            if x == startX && y == startY { return corners }
            let previous = direction
            if !onRight(direction) { direction = (direction + 1) % 4 }
            else if onRight((direction + 3) % 4) { direction = (direction + 3) % 4 }
            guard previous != direction else { continue }
            turns += 1
            if turns % step == 0 {
                if corners.count == 128 {
                    corners = stride(from: 0, to: 128, by: 2).map { corners[$0] }
                    step *= 2
                }
                corners.append(CGPoint(x: CGFloat(x) / CGFloat(w), y: CGFloat(y) / CGFloat(h)))
            }
        }
        return []
    }
}
