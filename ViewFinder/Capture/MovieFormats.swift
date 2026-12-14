import AVFoundation
import CoreVideo

enum MovieColor: String, CaseIterable, Identifiable {
    case standard, p3, hdr, log, log2, raw
    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "SDR"
        case .p3: return "P3"
        case .hdr: return "HDR · HLG"
        case .log: return "Apple Log"
        case .log2: return "Apple Log 2"
        case .raw: return "ProRes RAW"
        }
    }

    fileprivate var colorSpace: AVCaptureColorSpace? {
        switch self {
        case .standard: return .sRGB
        case .p3: return .P3_D65
        case .hdr: return .HLG_BT2020
        case .log: return .appleLog
        case .log2:
            if #available(iOS 26.0, *) { return .appleLog2 }
            return nil
        case .raw: return nil // Bayer sensor data has no baked-in display transfer function.
        }
    }
}

// Distinct active formats can share dimensions, frame rate and color space.
// Keeping x422 separate is what makes ProRes 422 codecs discoverable (Apple TN3104).
enum MovieSampling: String, CaseIterable, Identifiable {
    case yuv420, yuv422, bayer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .yuv420: return "4:2:0"
        case .yuv422: return "4:2:2"
        case .bayer: return "Bayer"
        }
    }

    fileprivate init?(pixelFormat: OSType) {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            self = .yuv420
        case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr8BiPlanarFullRange:
            self = .yuv422
        case kCVPixelFormatType_96VersatileBayerPacked12:
            guard #available(iOS 26.0, *) else { return nil }
            self = .bayer
        default: return nil
        }
    }
}

struct MovieProfile: Identifiable, Hashable {
    let width: Int
    let height: Int
    let fps: Int
    let color: MovieColor
    let sampling: MovieSampling

    init(width: Int, height: Int, fps: Int, color: MovieColor, sampling: MovieSampling = .yuv420) {
        self.width = width
        self.height = height
        self.fps = fps
        self.color = color
        self.sampling = color == .raw ? .bayer : sampling
    }

    var id: String { "\(width)x\(height)-\(fps)-\(color.rawValue)-\(sampling.rawValue)" }
    var title: String { "\(width)×\(height) · \(fps) fps · \(color.title) · \(sampling.title)" }
}

struct MovieCodec: Identifiable, Hashable {
    let type: AVVideoCodecType
    var id: String { type.rawValue }
    var title: String {
        if #available(iOS 26.0, *) {
            if type == .proResRAW { return "ProRes RAW" }
            if type == .proResRAWHQ { return "ProRes RAW HQ" }
        }
        if #available(iOS 18.0, *), type == .appleProRes4444XQ { return "ProRes 4444 XQ" }
        switch type {
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        case .proRes422: return "ProRes 422"
        case .proRes422HQ: return "ProRes 422 HQ"
        case .proRes422LT: return "ProRes 422 LT"
        case .proRes422Proxy: return "ProRes 422 Proxy"
        case .proRes4444: return "ProRes 4444"
        default: return type.rawValue
        }
    }
}

enum MovieFormats {
    private enum Failure: LocalizedError {
        case unsupportedProfile, unsupportedCodec
        var errorDescription: String? {
            switch self {
            case .unsupportedProfile: return "当前镜头不支持该视频规格，请重新选择。"
            case .unsupportedCodec: return "当前画面规格无法使用该编码，请重新选择。"
            }
        }
    }

    // Present common integer rates plus each format's top integer rate.
    // Use the actual duration bounds when validating, including for 120/240 fps.
    private static func rates(for format: AVCaptureDevice.Format) -> Set<Int> {
        var result = Set<Int>()
        for range in format.videoSupportedFrameRateRanges {
            let candidates = [24, 25, 30, 48, 50, 60, 90, 100, 120, 180, 200, 240, Int(range.maxFrameRate)]
            for fps in candidates where fps > 0 {
                let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
                if range.minFrameDuration <= duration && duration <= range.maxFrameDuration {
                    result.insert(fps)
                }
            }
        }
        return result
    }

    private static func candidates(for device: AVCaptureDevice) -> [MovieProfile: AVCaptureDevice.Format] {
        var result: [MovieProfile: AVCaptureDevice.Format] = [:]
        for format in device.formats {
            guard format.mediaType == .video,
                  !format.unsupportedCaptureOutputClasses.contains(where: { $0 == AVCaptureMovieFileOutput.self }),
                  let sampling = MovieSampling(pixelFormat: format.formatDescription.mediaSubType.rawValue)
            else { continue }
            let size = format.formatDescription.dimensions
            let colors: [MovieColor] = sampling == .bayer ? [.raw] : MovieColor.allCases.filter {
                guard let space = $0.colorSpace else { return false }
                return format.supportedColorSpaces.contains(space)
            }
            for fps in rates(for: format) {
                for color in colors {
                    let profile = MovieProfile(width: Int(size.width), height: Int(size.height),
                                               fps: fps, color: color, sampling: sampling)
                    // Avoid sacrificing resolution to pixel binning if there is an equivalent format.
                    if result[profile] == nil || (result[profile]?.isVideoBinned == true && !format.isVideoBinned) {
                        result[profile] = format
                    }
                }
            }
        }
        return result
    }

    static func profiles(for device: AVCaptureDevice) -> [MovieProfile] {
        let colors = MovieColor.allCases.map(\.rawValue)
        return candidates(for: device).keys.sorted { a, b in
            if a.color != b.color {
                return (colors.firstIndex(of: a.color.rawValue) ?? 0) < (colors.firstIndex(of: b.color.rawValue) ?? 0)
            }
            if a.sampling != b.sampling { return a.sampling.rawValue < b.sampling.rawValue }
            if a.width != b.width { return a.width > b.width }
            if a.height != b.height { return a.height > b.height }
            return a.fps < b.fps
        }
    }

    /// The caller sets the session to .inputPriority, disables automatic wide color
    /// and brackets this call in beginConfiguration/commitConfiguration.
    static func configure(_ profile: MovieProfile, device: AVCaptureDevice) throws {
        guard let format = candidates(for: device)[profile] else { throw Failure.unsupportedProfile }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = format
        if let space = profile.color.colorSpace { device.activeColorSpace = space }
        if #available(iOS 18.0, *), device.isAutoVideoFrameRateEnabled {
            device.isAutoVideoFrameRateEnabled = false
        }
        let duration = CMTime(value: 1, timescale: CMTimeScale(profile.fps))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
    }

    /// Only query this after the new capture graph has been committed.
    static func codecs(for output: AVCaptureMovieFileOutput) -> [MovieCodec] {
        guard let connection = output.connection(with: .video),
              output.supportedOutputSettingsKeys(for: connection).contains(AVVideoCodecKey),
              let source = connection.inputPorts.compactMap({ $0.input as? AVCaptureDeviceInput }).first
        else { return [] }
        let device = source.device
        let sourceType = device.activeFormat.formatDescription.mediaSubType.rawValue
        let isBayer = sourceType == kCVPixelFormatType_96VersatileBayerPacked12
        let isSDR = [.sRGB, AVCaptureColorSpace.P3_D65].contains(device.activeColorSpace)
        return output.availableVideoCodecTypes.compactMap { type in
            if #available(iOS 26.0, *) {
                let rawCodec = type == .proResRAW || type == .proResRAWHQ
                guard isBayer == rawCodec else { return nil }
            }
            // H.264 would discard the extended tonal range.
            guard isSDR || type != .h264 else { return nil }
            return MovieCodec(type: type)
        }
    }

    static func apply(_ codec: MovieCodec, to output: AVCaptureMovieFileOutput) throws {
        guard !output.isRecording, let connection = output.connection(with: .video),
              codecs(for: output).contains(codec) else { throw Failure.unsupportedCodec }
        output.setOutputSettings([AVVideoCodecKey: codec.type.rawValue], for: connection)
    }
}
