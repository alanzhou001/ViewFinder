import AVFoundation
import Foundation

enum CameraMode: String, CaseIterable, Identifiable {
    case photo, video
    var id: String { rawValue }
    var title: String { self == .photo ? "照片" : "视频" }
}

struct CameraLens: Identifiable, Hashable {
    let id: String
    let title: String
    let isFront: Bool
}

extension MovieProfile {
    // Format indices belong to one physical device. Preserve every user-selected property.
    func match(in profiles: [MovieProfile]) -> MovieProfile? {
        if profiles.contains(self) { return self }
        return profiles.first {
            $0.width == width && $0.height == height && $0.frameDuration == frameDuration
                && $0.color == color && $0.sampling == sampling && $0.pixelFormat == pixelFormat
        }
    }
}

enum PhotoFormat: String, CaseIterable, Identifiable {
    case heic, jpeg, raw, proRAW, rawHEIC, rawJPEG, proRAWHEIC, proRAWJPEG, liveHEIC, liveJPEG
    var id: String { rawValue }
    var title: String {
        switch self {
        case .heic: return "HEIC"
        case .jpeg: return "JPEG"
        case .raw: return "RAW"
        case .proRAW: return "ProRAW"
        case .rawHEIC: return "RAW + HEIC"
        case .rawJPEG: return "RAW + JPEG"
        case .proRAWHEIC: return "ProRAW + HEIC"
        case .proRAWJPEG: return "ProRAW + JPEG"
        case .liveHEIC: return "Live HEIC"
        case .liveJPEG: return "Live JPEG"
        }
    }

    var processedCodec: AVVideoCodecType? {
        switch self {
        case .heic, .rawHEIC, .proRAWHEIC, .liveHEIC: return .hevc
        case .jpeg, .rawJPEG, .proRAWJPEG, .liveJPEG: return .jpeg
        case .raw, .proRAW: return nil
        }
    }
    var isProRAW: Bool { self == .proRAW || self == .proRAWHEIC || self == .proRAWJPEG }
    var isLive: Bool { self == .liveHEIC || self == .liveJPEG }
    var hasRAW: Bool { self != .heic && self != .jpeg && !isLive }

    func quality(exposureMode: AVCaptureDevice.ExposureMode, exposureLocked: Bool) -> AVCapturePhotoOutput.QualityPrioritization {
        // Balanced fusion can override manual exposure in low light. Bayer always requires speed.
        if exposureLocked || exposureMode == .custom || exposureMode == .locked || (hasRAW && !isProRAW) {
            return .speed
        }
        return .balanced
    }
}

struct PhotoSize: Identifiable, Hashable {
    let width: Int
    let height: Int
    var id: String { "\(width)x\(height)" }
    var title: String { "\(Int((Double(width * height) / 1_000_000).rounded())) MP" }
    var dimensions: CMVideoDimensions {
        CMVideoDimensions(width: Int32(width), height: Int32(height))
    }

    init(_ value: CMVideoDimensions) {
        width = Int(value.width)
        height = Int(value.height)
    }
}

/// Connection flags only. A specific frame or photo still has to supply its own valid attachment.
struct PhotoMetadataStatus {
    var intrinsicsSupported = false
    var intrinsicsEnabled = false
    var depthSupported = false
    var depthEnabled = false
}

struct CameraState {
    var configurationID: UInt64 = 0
    var photoMetadata = PhotoMetadataStatus()
    var intrinsicsSupported: Bool { isRunning && mode == .photo && photoMetadata.intrinsicsSupported }
    var intrinsicsEnabled: Bool { isRunning && mode == .photo && photoMetadata.intrinsicsEnabled }
    var photoDepthSupported: Bool { isRunning && mode == .photo && photoMetadata.depthSupported }
    var photoDepthEnabled: Bool { isRunning && mode == .photo && photoMetadata.depthEnabled }
    // Photo preview, analysis and output share a physical axis when it can be resolved.
    var photoLayout = PhotoLayout(degrees: 0)
    var hardwareZoom = HardwareZoomStatus()
    var isZooming = false
    var rotationAngle: CGFloat = 90
    var captureRotationAngle: CGFloat = 90
    var zoomFactor: Double = 1
    var zoomSources: [ZoomSource] = []
    var photoInFlight = false
    var photoDirectionMatchesPreview: Bool {
        mode != .photo || (captureRotationAngle - rotationAngle).remainder(dividingBy: 360) == 0
    }
    var hasAudioInput = false
    var isRunning = false
    var permissionDenied = false
    var isBusy = false
    var isRecording = false
    var isMuted = false
    var canAnalyze = false
    var recordingStarted: Date?
    var errorMessage: String?
    var statusMessage: String?
    var mode: CameraMode = .photo
    var lenses: [CameraLens] = []
    var lens: CameraLens?
    var photoFormats: [PhotoFormat] = []
    var photoFormat: PhotoFormat = .heic
    var photoSizes: [PhotoSize] = []
    var photoSize: PhotoSize?
    var movieProfiles: [MovieProfile] = []
    var movieProfile: MovieProfile?
    var movieCodecs: [MovieCodec] = []
    var movieCodec: MovieCodec?
    var iso: Double = 0
    var shutter: Double = 0  // seconds
    var aperture: Double = 0
    var ev: Double = 0
    var isoRange: ClosedRange<Double>?
    var shutterRange: ClosedRange<Double>?
    var apertureRange: ClosedRange<Double>?
    var evRange: ClosedRange<Double>?
    var isManual = false
    var focusPosition: Double = 0
    var whiteBalanceTemperature: Double = 0
    var exposureLocked = false
    var focusLocked = false
    var whiteBalanceLocked = false
    var supportsManualExposure = false
    var supportsFocus = false
    var supportsWhiteBalance = false
    var hasParameterLock: Bool { exposureLocked || focusLocked || whiteBalanceLocked }
    mutating func clearParameterLocks() {
        exposureLocked = false
        isManual = false
        focusLocked = false
        whiteBalanceLocked = false
    }

    func retainsLocks(of previous: CameraState) -> Bool {
        (!previous.exposureLocked || (exposureLocked && iso == previous.iso && shutter == previous.shutter
            && aperture == previous.aperture))
            && (!previous.focusLocked || (focusLocked && focusPosition == previous.focusPosition))
            && (!previous.whiteBalanceLocked || (whiteBalanceLocked && whiteBalanceTemperature == previous.whiteBalanceTemperature))
    }
    var canCapture: Bool {
        guard isRunning, !isBusy, !isRecording, !permissionDenied else { return false }
        switch mode {
        case .photo: return photoFormats.contains(photoFormat)
        case .video:
            guard let movieCodec, let movieProfile else { return false }
            return (isMuted != hasAudioInput) && movieCodecs.contains(movieCodec)
                && movieProfiles.contains(movieProfile)
        }
    }

    // Leave out device identifiers and file paths. Only report active graph capabilities.
    var capabilityReport: String {
        var rows = [
            "ViewFinder · 接口报告，未经实拍核验",
            "镜头 \(lens?.title ?? "未连接") · 配置 \(configurationID) · \(mode.title)",
            "会话 \(isRunning ? "运行" : "停止") · 分析 \(canAnalyze ? "已连接" : "未连接") · 旋转 \(Int(rotationAngle))°",
            "光圈 ƒ/\(aperture) · ISO \(iso) · 快门 \(shutter) 秒 · EV \(ev)",
            "曝光锁 \(exposureLocked) · 对焦锁 \(focusLocked) · 白平衡锁 \(whiteBalanceLocked)",
            "存储 本机暂存 · 有仅添加授权时尝试存入相册"
        ]
        if mode == .photo {
            if isRunning {
                rows.append("分析帧内参 · 支持 \(intrinsicsSupported) · 交付开关 \(intrinsicsEnabled) · 逐帧核验")
                rows.append("照片深度 · 支持 \(photoDepthSupported) · 输出开关 \(photoDepthEnabled) · 未请求写入")
            }
            rows.append("预览 \(rotationAngle)° · 最近配置的成片方向 \(captureRotationAngle)°")
            rows.append("取景界面补偿 \(effectiveLayout.degrees)° · 相机控制变焦 \(hardwareZoom.isInstalled ? "已接入" : "未接入")")
            rows.append("显示 \(ZoomSource.label(displayZoomFactor)) · 当前镜头 \(ZoomSource.label(zoomFactor))")
            rows += zoomOptions.map { "\($0.title) · \($0.detail)" }
            rows.append("照片 \(photoFormats.map(\.title).joined(separator: "、"))")
            rows.append("尺寸上限 \(photoSizes.map(\.id).joined(separator: "、"))")
        } else {
            rows.append("当前 \(movieProfile?.title ?? "未选择") · \(movieCodec?.title ?? "未选择")")
            rows.append("音轨 \(isMuted ? "用户已静音" : hasAudioInput ? "已连接" : "不可用")")
            rows.append("当前可选编码 \(movieCodecs.map(\.title).joined(separator: "、"))")
        }
        rows.append("视频输入候选（切换后需重新检查编码）")
        rows += movieProfiles.map(\.title)
        return rows.joined(separator: "\n")
    }
}
