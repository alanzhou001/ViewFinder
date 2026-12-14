import AVFoundation
import simd

/// Pixel coordinates in one upright, unmirrored analysis buffer. This metadata
/// does not calibrate a preview layer, a saved photo or a world-space ray.
struct FrameIntrinsics {
    let fx, fy, cx, cy: Double
    let size: CGSize
    let sampleTime: TimeInterval
    private let binding: Binding

    private struct Binding: Equatable {
        let version: UInt64
        let lens: CameraLens
        let zoom: Double
        let rotation: CGFloat
        let layout: PhotoLayout
        let format: PhotoFormat
        let photoSize: PhotoSize?

        init?(_ state: CameraState) {
            guard state.mode == .photo, state.isRunning, state.canAnalyze, !state.permissionDenied,
                  state.intrinsicsSupported, state.intrinsicsEnabled, let lens = state.lens,
                  state.photoDirectionMatchesPreview, !state.isZooming, state.zoomFactor.isFinite,
                  state.zoomFactor >= 1, state.rotationAngle.isFinite,
                  state.rotationAngle.remainder(dividingBy: 90) == 0 else { return nil }
            version = state.configurationID
            self.lens = lens
            zoom = state.zoomFactor
            rotation = state.rotationAngle
            layout = state.effectiveLayout
            format = state.photoFormat
            photoSize = state.photoSize
        }
    }

    /// Top-left pixel coordinates in the actual delivered buffer, independent of the lens metadata.
    static func aperture(_ sample: CMSampleBuffer) -> CGRect? {
        guard CMSampleBufferIsValid(sample), CMSampleBufferDataIsReady(sample),
              CMSampleBufferGetNumSamples(sample) == 1,
              let image = CMSampleBufferGetImageBuffer(sample),
              let format = CMSampleBufferGetFormatDescription(sample),
              CMFormatDescriptionGetMediaType(format) == kCMMediaType_Video,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              CMFormatDescriptionGetMediaSubType(format) == kCVPixelFormatType_32BGRA else { return nil }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        guard dimensions.width == CVPixelBufferGetWidth(image), dimensions.height == CVPixelBufferGetHeight(image) else {
            return nil
        }
        let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        let clean = CMVideoFormatDescriptionGetCleanAperture(format, originIsAtTopLeft: true)
        guard clean.width > 0, clean.height > 0, CGRect(origin: .zero, size: size).contains(clean),
              CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true,
                                                                  useCleanAperture: false) == size else { return nil }
        return clean
    }

    /// kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix uses a column-major
    /// matrix_float3x3, including the SIMD padding, with a top-left origin.
    static func read(_ sample: CMSampleBuffer, state: CameraState,
                     now: TimeInterval = CMClockGetTime(CMClockGetHostTimeClock()).seconds) -> Self? {
        guard let binding = Binding(state), let clean = aperture(sample) else { return nil }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sample)
        guard timestamp.isNumeric, timestamp.epoch == 0, fresh(timestamp.seconds, now: now),
              let image = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              let format = CMSampleBufferGetFormatDescription(sample),
              CMVideoFormatDescriptionMatchesImageBuffer(format, imageBuffer: image),
              let bytes = CMGetAttachment(sample, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                                         attachmentModeOut: nil) as? Data,
              bytes.count == MemoryLayout<simd_float3x3>.size else { return nil }

        let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        // Do not infer the intrinsic reference plane of a cropped format.
        guard clean == CGRect(origin: .zero, size: size) else { return nil }
        var matrix = matrix_identity_float3x3
        // CFData is not guaranteed to satisfy the alignment of a SIMD matrix.
        _ = withUnsafeMutableBytes(of: &matrix) { bytes.copyBytes(to: $0) }
        guard valid(matrix, size: size) else { return nil }
        return Self(fx: Double(matrix[0][0]), fy: Double(matrix[1][1]),
                    cx: Double(matrix[2][0]), cy: Double(matrix[2][1]),
                    size: size, sampleTime: timestamp.seconds, binding: binding)
    }

    static func valid(_ matrix: simd_float3x3, size: CGSize) -> Bool {
        let (x, y, center) = matrix.columns
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              x.x.isFinite, x.x > 0, y.y.isFinite, y.y > 0,
              x.y == 0, x.z == 0, y.x == 0, y.z == 0, center.z == 1 else { return false }
        return (0..<size.width).contains(CGFloat(center.x)) && (0..<size.height).contains(CGFloat(center.y))
    }

    private static func fresh(_ time: TimeInterval, now: TimeInterval) -> Bool {
        time.isFinite && now.isFinite && time >= 0 && time <= now && now - time <= 0.2
    }

    func isCurrent(state: CameraState, sampleTime: TimeInterval, size: CGSize, now: TimeInterval) -> Bool {
        self.sampleTime == sampleTime && self.size == size && Self.fresh(sampleTime, now: now)
            && Binding(state) == binding
    }

    var normalizedPrincipalPoint: CGPoint { CGPoint(x: cx / size.width, y: cy / size.height) }

    var report: String {
        String(format: "分析帧 %.0f × %.0f px · fx %.2f · fy %.2f · cx %.2f · cy %.2f px · 未标定成片",
               size.width, size.height, fx, fy, cx, cy)
    }
}
