import AVFoundation
import Photos

struct CameraError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A fresh delegate per shutter press. The original DNG, JPEG, HEIC or MOV
/// bytes never pass through the guidance or grading pipelines.
final class CaptureWriter: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    private let baseURL: URL
    private let format: PhotoFormat?
    private let started: () -> Void
    private let finished: (Result<String, Error>) -> Void

    private var still: URL?
    private var raw: URL?
    private var liveMovie: URL?
    private var processingError: Error?

    init(format: PhotoFormat?, started: @escaping () -> Void,
         finished: @escaping (Result<String, Error>) -> Void) throws {
        let folder = URL.documentsDirectory.appending(path: "Originals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        baseURL = folder.appending(path: "VF_\(UUID().uuidString)", directoryHint: .notDirectory)
        self.format = format
        self.started = started
        self.finished = finished
    }

    var movieURL: URL { baseURL.appendingPathExtension("mov") }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        do {
            if let error { throw error }
            guard let data = photo.fileDataRepresentation() else { throw CameraError("无法读取照片数据") }
            let suffix = photo.isRawPhoto ? "dng" : (format?.processedCodec == .hevc ? "heic" : "jpg")
            let file = baseURL.appendingPathExtension(suffix)
            try data.write(to: file, options: [.atomic])
            if photo.isRawPhoto { raw = file } else { still = file }
        } catch {
            processingError = error
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                     duration: CMTime, photoDisplayTime: CMTime, resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        if let error { processingError = error } else { liveMovie = outputFileURL }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        guard let format, error == nil, processingError == nil,
              !format.hasRAW || raw != nil,
              format.processedCodec == nil || still != nil,
              !format.isLive || liveMovie != nil, let main = still ?? raw else {
            incomplete(error ?? processingError)
            return
        }
        var resources: [(PHAssetResourceType, URL)] = [(.photo, main)]
        if let raw, still != nil { resources.append((.alternatePhoto, raw)) }
        if let liveMovie { resources.append((.pairedVideo, liveMovie)) }
        save(resources)
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        started()
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        if let error, (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool != true {
            incomplete(error)
            return
        }
        save([(.video, outputFileURL)], interrupted: error != nil)
    }

    private func incomplete(_ error: Error?) {
        let reason = error?.localizedDescription ?? "缺少部分文件"
        let retained = [still, raw, movieURL].compactMap { $0 }.contains { FileManager.default.fileExists(atPath: $0.path) }
        let suffix = retained ? "。已写入的文件保留在「文件」的 ViewFinder/Originals 中" : ""
        finished(.failure(CameraError("拍摄未完成 · \(reason)\(suffix)")))
    }

    private func save(_ files: [(PHAssetResourceType, URL)], interrupted: Bool = false) {
        // Keep staged originals if access is denied, Photos rejects the format,
        // or the process is suspended. Remove them only after a successful import.
        let retained = "原片保留在「文件」的 ViewFinder/Originals 中"
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [self] access in
            guard access == .authorized || access == .limited else {
                finished(.failure(CameraError("未获相册写入权限，\(retained)")))
                return
            }
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                for (type, file) in files {
                    request.addResource(with: type, fileURL: file, options: nil)
                }
            } completionHandler: { [self] success, error in
                guard success else {
                    finished(.failure(CameraError("未能写入相册，\(retained)。\(error?.localizedDescription ?? "")")))
                    return
                }
                for (_, file) in files { try? FileManager.default.removeItem(at: file) }
                finished(.success(interrupted ? "录像提前结束，已保存可用片段" : "已保存到相册"))
            }
        }
    }
}
