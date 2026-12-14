import AVFoundation

/// Isolated diagnostics for an already delivered processed photo. Never requests
/// depth, enables an output, changes an image or exposes depth values as distances.
struct PhotoDepth {
    let size: CGSize
    let coverage: Coverage
    let filtered: Bool
    let absoluteAccuracyReported: Bool

    struct Coverage: Equatable {
        let positiveSamples: Int
        let totalSamples: Int
    }

    private init(size: CGSize, coverage: Coverage, filtered: Bool, absoluteAccuracyReported: Bool) {
        self.size = size
        self.coverage = coverage
        self.filtered = filtered
        self.absoluteAccuracyReported = absoluteAccuracyReported
    }

    static func inspect(_ photo: AVCapturePhoto?, requestID: Int64) -> Self? {
        guard let photo, !photo.isRawPhoto, photo.resolvedSettings.uniqueID == requestID,
              let depth = photo.depthData, depth.depthDataQuality == .high,
              let calibration = depth.cameraCalibrationData else { return nil }
        let reference = calibration.intrinsicMatrixReferenceDimensions
        let dimensions = photo.resolvedSettings.photoDimensions
        let image = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        let buffer = depth.depthDataMap
        let map = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        guard FrameIntrinsics.valid(calibration.intrinsicMatrix, size: reference),
              sameAspect(image, reference), sameAspect(map, reference),
              let coverage = sample(buffer, type: depth.depthDataType) else { return nil }
        // Same aspect is only a consistency check. Lens distortion, orientation
        // and registration to the preview have not been independently verified.
        return Self(size: map, coverage: coverage, filtered: depth.isDepthDataFiltered,
                    absoluteAccuracyReported: depth.depthDataAccuracy == .absolute)
    }

    static func sameAspect(_ size: CGSize, _ reference: CGSize) -> Bool {
        guard [size.width, size.height, reference.width, reference.height].allSatisfy({
            $0.isFinite && $0 > 0 && $0.rounded() == $0
        }) else { return false }
        let left = size.width * reference.height
        return left.isFinite && left == size.height * reference.width
    }

    /// Sample at most 16 × 16 pixels. Expose only validity counts, including
    /// holes. Depth and disparity both require positive, finite input values.
    static func sample(_ buffer: CVPixelBuffer, type: OSType) -> Coverage? {
        let stride: Int
        switch type {
        case kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DisparityFloat16: stride = 2
        case kCVPixelFormatType_DepthFloat32, kCVPixelFormatType_DisparityFloat32: stride = 4
        default: return nil
        }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, !CVPixelBufferIsPlanar(buffer),
              type == CVPixelBufferGetPixelFormatType(buffer),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let pitch = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), width <= pitch / stride,
              pitch > 0, height <= CVPixelBufferGetDataSize(buffer) / pitch else { return nil }
        let rows = min(16, height), columns = min(16, width)
        var positive = 0
        for row in 0..<rows {
            let y = (2 * row + 1) * height / (2 * rows)
            for column in 0..<columns {
                let x = (2 * column + 1) * width / (2 * columns)
                let pixel = UnsafeRawPointer(base.advanced(by: y * pitch + x * stride))
                let value = stride == 2 ? Float(Float16(bitPattern: pixel.loadUnaligned(as: UInt16.self)))
                    : pixel.loadUnaligned(as: Float.self)
                if value.isFinite && value > 0 { positive += 1 }
            }
        }
        guard positive > 0 else { return nil }
        return Coverage(positiveSamples: positive, totalSamples: rows * columns)
    }
}
