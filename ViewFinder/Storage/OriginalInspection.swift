import AVFoundation
import ImageIO
import UniformTypeIdentifiers

struct VideoExpectation: Codable {
    let width: Int
    let height: Int
    let fps: Double
    let codec: String?
    let color: String

    init(_ profile: MovieProfile, codec: MovieCodec?) {
        width = profile.width
        height = profile.height
        fps = profile.frameRate
        self.codec = codec?.type.rawValue
        color = profile.color.rawValue
    }

    func matchesColor(transfer: String?, primaries: String?, log: String?) -> Bool {
        let isHLG = transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        let isSDR = transfer == (kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
            || transfer == (kCMFormatDescriptionTransferFunction_sRGB as String)
        switch MovieColor(rawValue: color) {
        case .standard:
            return isSDR && log == nil && primaries == (kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
        case .p3:
            return isSDR && log == nil && primaries == (kCMFormatDescriptionColorPrimaries_P3_D65 as String)
        case .hdr:
            return isHLG && log == nil && primaries == (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
        case .log:
            guard #available(iOS 17.2, *) else { return false }
            return log == (kCMFormatDescriptionLogTransferFunction_AppleLog as String)
        case .log2:
            guard #available(iOS 26.0, *) else { return false }
            return log == (kCVImageBufferLogTransferFunction_AppleLog2 as String)
        case .raw, nil: return false
        }
    }

    func matchesFrameRate(_ measured: Double) -> Bool {
        // Keep integer and 1000/1001 siblings distinct, including 24 and 23.976.
        // A variable or imprecisely reported nominal rate requires review.
        let tolerance = min(0.005, fps / 4004)
        return measured.isFinite && fps.isFinite && fps > 0 && abs(measured - fps) < tolerance
    }
}

struct OriginalInspection {
    let summary: String
    let mismatch: String?
    var thumbnail: CGImage?

    static func isRegular(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink == false && (values.fileSize ?? 0) > 0
    }

    static func check(_ url: URL, part: OriginalPart, ticket: OriginalTicket) async throws -> OriginalInspection {
        guard isRegular(url) else { throw CameraError("原件不存在") }
        if part == .mov { return try await movie(url, ticket: ticket) }
        return try photo(url, part: part, ticket: ticket)
    }

    // The capture graph disables mirroring. Compare the full linear transform
    // to reject a reflected or scaled track even if its first column looks right.
    static func matchesRotation(_ transform: CGAffineTransform, expectedDegrees: Double) -> Bool {
        let expected = CGAffineTransform(rotationAngle: expectedDegrees * .pi / 180)
        return abs(transform.a - expected.a) < 0.001 && abs(transform.b - expected.b) < 0.001
            && abs(transform.c - expected.c) < 0.001 && abs(transform.d - expected.d) < 0.001
    }

    private static func photo(_ url: URL, part: OriginalPart, ticket: OriginalTicket) throws -> OriginalInspection {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
            throw CameraError("照片结构不完整")
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw CameraError("无法回读照片")
        }
        let matches: Bool
        switch part {
        case .jpg: matches = type == UTType.jpeg.identifier
        case .heic: matches = type == UTType.heic.identifier
        case .dng: matches = type == "com.adobe.raw-image" || properties[kCGImagePropertyDNGDictionary] != nil
        case .mov: matches = false
        }
        var orientationMatches = (1...8).contains(orientation)
        if let expected = ticket.expectedRotationDegrees {
            let degrees: [Int: Double] = [1: 0, 6: 90, 3: 180, 8: 270]
            orientationMatches = degrees[orientation].map {
                matchesRotation(CGAffineTransform(rotationAngle: $0 * .pi / 180), expectedDegrees: expected)
            } ?? false
        }
        return OriginalInspection(summary: "\(type) · \(width)×\(height) · EXIF \(orientation)",
                                  mismatch: matches && orientationMatches ? nil : "照片格式或方向不符",
                                  thumbnail: thumbnail)
    }

    // Decode an actual sample. A declared audio track with no samples is not proof of sound.
    private static func decodes(_ track: AVAssetTrack, from asset: AVAsset, audio: Bool) -> Bool {
        guard let reader = try? AVAssetReader(asset: asset) else { return false }
        let settings: [String: Any] = audio
            ? [AVFormatIDKey: kAudioFormatLinearPCM]
            : [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        guard reader.startReading() else { return false }
        defer { reader.cancelReading() }
        guard let sample = output.copyNextSampleBuffer() else { return false }
        return sample.isValid && sample.dataReadiness == .ready && sample.numSamples > 0
    }

    private static func movie(_ url: URL, ticket: OriginalTicket) async throws -> OriginalInspection {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, try await asset.load(.isPlayable),
              let video = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await video.load(.formatDescriptions).first,
              decodes(video, from: asset, audio: false) else { throw CameraError("视频无法播放") }
        let (size, transform, fps) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let frame = CGRect(origin: .zero, size: size).applying(transform)
        guard !frame.isEmpty, frame.width.isFinite, frame.height.isFinite else {
            throw CameraError("视频方向或画幅无效")
        }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let hasAudio = audio.contains { decodes($0, from: asset, audio: true) }
        let codec = format.mediaSubType.rawValue
        let code = String(bytes: withUnsafeBytes(of: codec.bigEndian) { Array($0) }, encoding: .ascii) ?? "?"
        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        let primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
        var log: String?
        if #available(iOS 17.2, *) {
            log = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_LogTransferFunction) as? String
        }
        let color = [primaries, log ?? transfer].compactMap { $0 }.joined(separator: " / ")
        let rotation = atan2(transform.b, transform.a) * 180 / .pi
        let summary = String(format: "%@ · %.0f×%.0f · %.0f° · %.3f fps · %.2f s · %@ · %@",
                             code, frame.width, frame.height, rotation, fps, duration,
                             hasAudio ? "有音轨" : "无有效音轨", color.isEmpty ? "色彩未知" : color)
        var issues: [String] = []
        if let expected = ticket.expectedRotationDegrees, !matchesRotation(transform, expectedDegrees: expected) {
            issues.append("视频方向不符")
        }
        if ticket.requiresAudio && !hasAudio { issues.append("缺少可读音轨") }
        if !ticket.requiresAudio && !audio.isEmpty { issues.append("静音录像含音轨") }
        if let expected = ticket.profile {
            let width = CGFloat(expected.width), height = CGFloat(expected.height)
            if size.width != width || size.height != height {
                issues.append("视频尺寸不符")
            }
            if !expected.matchesFrameRate(Double(fps)) { issues.append("视频帧率不符或待核验") }
            if let expectedCodec = expected.codec, code != expectedCodec {
                issues.append("视频编码不符")
            }
            if !expected.matchesColor(transfer: transfer, primaries: primaries, log: log) {
                issues.append("视频色彩与请求不符或缺少标记")
            }
        }
        return OriginalInspection(summary: summary, mismatch: issues.isEmpty ? nil : issues.joined(separator: "，"))
    }
}
