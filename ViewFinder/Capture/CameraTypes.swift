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

struct CameraState {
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
    var canCapture: Bool {
        isRunning && !isBusy && (mode == .photo ? photoFormats.contains(photoFormat) : movieCodec != nil)
    }
}
