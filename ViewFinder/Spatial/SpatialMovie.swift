#if DEBUG
import AVFoundation
import UIKit

/// Keep original AR frame timestamps and audio PTS. A different epoch, a gap in
/// sound or an out-of-order packet invalidates the trial; never retime to fake sync.
struct TrialClock {
    // V3 T10 review threshold. Timing consistency alone cannot prove lip sync.
    static let tolerance = 0.080
    private(set) var firstVideo: Double?
    private(set) var firstAudio: Double?
    private(set) var video: Double?
    private(set) var audio: Double?
    private(set) var audioEnd: Double?
    private(set) var audioDuration = 0.0
    private(set) var largestFrameGap = 0.0
    private(set) var largestAudioGap = 0.0

    mutating func acceptVideo(_ seconds: Double) throws -> Bool {
        guard seconds.isFinite, seconds >= 0, seconds > (video ?? -1) else {
            throw CameraError("视频时间戳无效")
        }
        if let video, firstVideo != nil { largestFrameGap = max(largestFrameGap, seconds - video) }
        video = seconds
        guard let audio else { return false }
        guard abs(seconds - audio) < 1 else { throw CameraError("音频中断或时钟不一致") }
        if firstVideo == nil { firstVideo = seconds }
        return true
    }

    mutating func acceptAudio(_ seconds: Double, duration: Double) throws -> Bool {
        guard seconds.isFinite, seconds >= 0, seconds > (audio ?? -1),
              duration.isFinite, duration > 0, (seconds + duration).isFinite else {
            throw CameraError("音频时间戳或时长无效")
        }
        audio = seconds
        guard let video else { return false }
        guard abs(seconds - video) < 1 else { throw CameraError("视频中断或时钟不一致") }
        guard let firstVideo, seconds >= firstVideo else { return false }
        if let audioEnd { largestAudioGap = max(largestAudioGap, abs(seconds - audioEnd)) }
        audioEnd = seconds + duration
        audioDuration += duration
        if firstAudio == nil { firstAudio = seconds }
        return true
    }

    func complete(fps: Int) -> Bool {
        guard fps > 0, let firstVideo, let firstAudio, let video, let audioEnd else { return false }
        let interval = 1 / Double(fps)
        let end = video + interval
        return abs(firstAudio - firstVideo) <= Self.tolerance
            && abs(audioEnd - end) <= Self.tolerance
            && abs(audioDuration - (end - firstVideo)) <= Self.tolerance
            && largestFrameGap <= interval + Self.tolerance && largestAudioGap <= Self.tolerance
    }

    func matchesTracks(fps: Int, picture: (start: Double, duration: Double),
                       sound: (start: Double, duration: Double)) -> Bool {
        guard complete(fps: fps), let video, let firstVideo,
              picture.duration > 0, sound.duration > 0 else { return false }
        return abs(picture.start - sound.start) <= Self.tolerance
            && abs(picture.start + picture.duration - sound.start - sound.duration) <= Self.tolerance
            && abs(picture.duration - (video + 1 / Double(fps) - firstVideo)) <= Self.tolerance
            && abs(sound.duration - audioDuration) <= Self.tolerance
    }

    func summary(fps: Int) -> String {
        guard fps > 0, let firstVideo, let firstAudio, let video, let audioEnd else { return "未取得两路有效首帧" }
        return String(format: "首尾差 %+.0f / %+.0f ms，音频 %.3f s，最大视频间隔 %.0f ms，最大音频断续 %.0f ms",
                      (firstAudio - firstVideo) * 1000, (audioEnd - video - 1 / Double(fps)) * 1000,
                      audioDuration, largestFrameGap * 1000, largestAudioGap * 1000)
    }
}

/// Copy only supported SDR tags actually present in the AR capture buffer.
private struct SpatialColor: Equatable {
    let primaries: String?
    let transfer: String?
    let matrix: String?

    init(_ image: CVPixelBuffer) {
        primaries = CVBufferCopyAttachment(image, kCVImageBufferColorPrimariesKey, nil) as? String
        transfer = CVBufferCopyAttachment(image, kCVImageBufferTransferFunctionKey, nil) as? String
        matrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, nil) as? String
    }

    var settings: [String: String]? {
        guard let primaries, primaries == AVVideoColorPrimaries_ITU_R_709_2, let transfer, let matrix,
              matrix == AVVideoYCbCrMatrix_ITU_R_709_2 || matrix == AVVideoYCbCrMatrix_ITU_R_601_4 else { return nil }
        if transfer != AVVideoTransferFunction_ITU_R_709_2 {
            guard #available(iOS 18, *), transfer == AVVideoTransferFunction_IEC_sRGB else { return nil }
        }
        return [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: matrix]
    }
}

/// Called only on the AR delegate queue. The adaptor gets the unmodified camera
/// pixel buffer, never the image used by SwiftUI to present the test overlay.
final class SpatialMovie {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let ticket: OriginalTicket
    private let profile: MovieProfile
    private let color: SpatialColor
    private var started = false
    private(set) var clock = TrialClock()

    static func expectedRotation(_ orientation: UIInterfaceOrientation) throws -> Double {
        switch orientation {
        case .landscapeRight: return 0
        case .landscapeLeft: return 180
        case .portrait: return 90
        case .portraitUpsideDown: return -90
        default: throw CameraError("无法确认界面方向")
        }
    }

    static func open(profile: MovieProfile, orientation: UIInterfaceOrientation,
                     source: CVPixelBuffer) throws -> SpatialMovie {
        let degrees = try expectedRotation(orientation)
        let ticket = try OriginalStore.shared.prepare(
            format: nil, requiresAudio: true, profile: VideoExpectation(profile, codec: MovieCodec(type: .h264)),
            expectedRotationDegrees: degrees
        )
        do {
            return try SpatialMovie(ticket: ticket, profile: profile, degrees: degrees, color: SpatialColor(source))
        } catch {
            Task { _ = try? await OriginalStore.shared.finish(ticket, interrupted: true) }
            throw error
        }
    }

    private init(ticket: OriginalTicket, profile: MovieProfile, degrees: Double, color: SpatialColor) throws {
        self.ticket = ticket
        self.profile = profile
        self.color = color
        writer = try AVAssetWriter(outputURL: ticket.file(.mov, in: OriginalStore.shared.folder), fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: profile.width, AVVideoHeightKey: profile.height,
            AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: profile.fps]
        ]
        if let tags = color.settings { settings[AVVideoColorPropertiesKey] = tags }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw CameraError("写入器不支持本次画面规格或色彩标签")
        }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
        ])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        video.transform = CGAffineTransform(rotationAngle: degrees * .pi / 180)
        video.expectsMediaDataInRealTime = true
        audio.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw CameraError("该规格无法添加视频轨") }
        writer.add(video)
        guard writer.canAdd(audio) else { throw CameraError("该规格无法添加音轨") }
        writer.add(audio)
        guard writer.startWriting() else { throw CameraError("无法启动试录写入") }
    }

    func append(image: CVPixelBuffer, time: Double) throws {
        guard CVPixelBufferGetWidth(image) == profile.width, CVPixelBufferGetHeight(image) == profile.height else {
            throw CameraError("相机实际尺寸与请求不符")
        }
        guard SpatialColor(image) == color else { throw CameraError("录制期间原始色彩标签变化") }
        guard try clock.acceptVideo(time) else { return }
        let pts = CMTime(seconds: time, preferredTimescale: 1_000_000_000)
        guard writer.status == .writing else { throw CameraError("视频写入中断") }
        if !started {
            writer.startSession(atSourceTime: pts)
            started = true
        }
        guard video.isReadyForMoreMediaData, adaptor.append(image, withPresentationTime: pts) else {
            throw CameraError("写入器无法继续接收视频")
        }
    }

    func append(sound: CMSampleBuffer) throws {
        var duration = sound.duration.seconds
        if !duration.isFinite || duration <= 0,
           let description = sound.formatDescription?.audioStreamBasicDescription,
           description.mFormatID == kAudioFormatLinearPCM, description.mSampleRate > 0 {
            duration = Double(sound.numSamples) / description.mSampleRate
        }
        guard try clock.acceptAudio(sound.presentationTimeStamp.seconds, duration: duration) else { return }
        guard started, writer.status == .writing, audio.isReadyForMoreMediaData, audio.append(sound) else {
            throw CameraError("写入器无法继续接收音频")
        }
    }

    private static func checkFile(_ url: URL, clock: TrialClock, fps: Int) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        guard let picture = try await asset.loadTracks(withMediaType: .video).first,
              let sound = try await asset.loadTracks(withMediaType: .audio).first else { return false }
        let v = try await picture.load(.timeRange)
        let a = try await sound.load(.timeRange)
        return clock.matchesTracks(fps: fps, picture: (v.start.seconds, v.duration.seconds),
                                   sound: (a.start.seconds, a.duration.seconds))
    }

    func finish(interrupted: Bool, completion: @escaping (String) -> Void) {
        let fps = profile.fps
        let incomplete = interrupted || !started
        let finalize = { [ticket, writer, clock, color] in
            Task {
                do {
                    var notes = [clock.summary(fps: fps)]
                    if color.settings == nil { notes.append("原始 SDR 色彩标签待核验") }
                    let verified = writer.status == .completed
                        ? (try? await Self.checkFile(writer.outputURL, clock: clock, fps: fps)) == true : false
                    if !verified { notes.append("声画时长、连续性或文件回读不符") }
                    let record = try await OriginalStore.shared.finish(
                        ticket, interrupted: incomplete || !verified || color.settings == nil
                    )
                    completion((["A06 · \(ticket.id.uuidString.prefix(8)) · \(record.message)"]
                                + record.readback + notes).joined(separator: "\n"))
                } catch {
                    completion("请核对本地暂存与相册，试录回执未确认")
                }
            }
        }
        guard writer.status == .writing, started else {
            if writer.status == .writing { writer.cancelWriting() } // Session never started, no samples written.
            _ = finalize()
            return
        }
        video.markAsFinished()
        audio.markAsFinished()
        writer.finishWriting { _ = finalize() }
    }
}
#endif
