import CoreImage
import CoreTransferable
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

enum DevelopFailure: LocalizedError {
    case unreadable, raw, render, permission

    var errorDescription: String? {
        switch self {
        case .unreadable: return "无法读取照片。请确认原片已下载，或从「文件」选择图片。"
        case .raw: return "系统无法解码这张 RAW。请换一张照片，或先导出为 HEIF、JPEG。"
        case .render: return "无法渲染照片，请换一张照片或减少调整。"
        case .permission: return "需要添加照片的权限。请在「设置」中允许 ViewFinder 添加照片。"
        }
    }
}

/// A picker URL is valid only within the transfer callback. Keep a private copy
/// until its last pending preview/export finishes, even if the editor closes.
final class DevelopFile: Transferable, Sendable {
    let url: URL
    init(copying source: URL) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(source.pathExtension)
        try FileManager.default.copyItem(at: source, to: url)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            try DevelopFile(copying: file.file)
        }
    }
}

struct DevelopFrame: Sendable {
    let file: DevelopFile
    let before: CGImage
    let advice: DevelopAdvice
    let format: String
    var isRaw: Bool { format == "DNG" || format == "RAW" }
}

enum DevelopOutput: String, CaseIterable {
    case jpeg = "JPEG"
    case heif = "HEIF 10 位"
}

actor DevelopRenderer {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let display = CGColorSpace(name: CGColorSpace.displayP3)!
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private let previewLimit = 1536

    func loadDocument(_ url: URL) throws -> DevelopFrame {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        return try load(DevelopFile(copying: url))
    }

    func load(_ file: DevelopFile) throws -> DevelopFrame {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(file.url as CFURL, nil),
              let typeID = CGImageSourceGetType(source),
              let type = UTType(typeID as String) else { throw DevelopFailure.unreadable }
        let ext = file.url.pathExtension.lowercased()
        let isDNG = type.identifier == "com.adobe.raw-image" || ext == "dng"
        let raw = isDNG || type.conforms(to: .rawImage)
        let original: CGImage
        if raw {
            let image = try decodeRaw(file, preview: true)
            original = try render(image)
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: previewLimit
            ]
            let index = CGImageSourceGetPrimaryImageIndex(source)
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            else { throw DevelopFailure.unreadable }
            original = image
        }
        let format = raw ? (isDNG ? "DNG" : "RAW") : (type.preferredFilenameExtension ?? ext).uppercased()
        let advice = analyze(CIImage(cgImage: original))
        return DevelopFrame(file: file, before: original, advice: advice, format: format)
    }

    func preview(_ frame: DevelopFrame, settings: DevelopAdjustments) throws -> CGImage {
        try Task.checkCancellation()
        guard settings != .init() else { return frame.before }
        return try render(adjust(CIImage(cgImage: frame.before), settings))
    }

    func save(_ frame: DevelopFrame, settings: DevelopAdjustments, format: DevelopOutput,
              committing: @MainActor () -> Void) async throws {
        try Task.checkCancellation()
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else { throw DevelopFailure.permission }
        try Task.checkCancellation()
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(format == .jpeg ? "jpg" : "heic")
        defer { try? FileManager.default.removeItem(at: target) }

        try renderCopy(frame, settings: settings, format: format, to: target)
        try Task.checkCancellation()
        await committing()
        try Task.checkCancellation()
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard current == .authorized || current == .limited else { throw DevelopFailure.permission }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: target, options: nil)
        }
    }

    func renderCopy(_ frame: DevelopFrame, settings: DevelopAdjustments, format: DevelopOutput, to target: URL) throws {
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: target.path) else { throw DevelopFailure.render }
        // Always render from the source at full size. Only a new, flattened asset is added.
        try autoreleasepool {
            let input: CIImage
            if frame.isRaw {
                input = try decodeRaw(frame.file, preview: false)
            } else if let original = CIImage(contentsOf: frame.file.url, options: [.applyOrientationProperty: true]) {
                input = original
            } else {
                throw DevelopFailure.unreadable
            }
            let result = adjust(input, settings).settingProperties([:])
            let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            if format == .jpeg {
                try context.writeJPEGRepresentation(of: result, to: target, colorSpace: sRGB, options: [quality: 0.96])
            } else {
                try context.writeHEIF10Representation(of: result, to: target, colorSpace: display, options: [quality: 0.96])
            }
        }
        guard let source = CGImageSourceCreateWithURL(target as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0, image.height > 0 else { throw DevelopFailure.render }
    }

    private func decodeRaw(_ file: DevelopFile, preview: Bool) throws -> CIImage {
        guard let raw = CIRAWFilter(imageURL: file.url) else { throw DevelopFailure.raw }
        if preview {
            let edge = max(raw.nativeSize.width, raw.nativeSize.height)
            raw.scaleFactor = Float(min(1, CGFloat(previewLimit) / max(edge, 1)))
        }
        guard let output = raw.outputImage else { throw DevelopFailure.raw }
        return output
    }

    private func render(_ image: CIImage) throws -> CGImage {
        guard let result = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: display)
        else { throw DevelopFailure.render }
        return result
    }

    private func analyze(_ input: CIImage) -> DevelopAdvice {
        let side = 96
        let sample = input.transformed(by: .init(scaleX: CGFloat(side) / input.extent.width,
                                                 y: CGFloat(side) / input.extent.height))
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        context.render(sample, toBitmap: &rgba, rowBytes: side * 4, bounds: sample.extent,
                       format: .RGBA8, colorSpace: sRGB)
        return DevelopAdvice(rgba: rgba)
    }

    private func adjust(_ input: CIImage, _ values: DevelopAdjustments) -> CIImage {
        var image = input
        if values.exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: values.exposure])
        }
        if values.warmth != 0 {
            let gain = CGFloat(values.warmth * 0.0035)
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1 + gain, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1 - gain, w: 0)
            ])
        }
        if values.shadows != 0 || values.highlights != 0 {
            // Tone curve operates in perceptual gamma, with a fixed midpoint.
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + CGFloat(values.shadows) * 0.0012),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 + CGFloat(values.highlights) * 0.0012)
            ])
        }
        if values.contrast != 0 || values.saturation != 0 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + values.contrast * 0.004,
                kCIInputSaturationKey: 1 + values.saturation * 0.01
            ])
        }
        return image.cropped(to: input.extent)
    }
}
