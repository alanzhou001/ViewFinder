import AVFoundation

struct CameraError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// One delegate, ticket and serial queue per shutter. The camera's encoded bytes
/// go directly to the staging directory. Only a decoded copy reaches analysis.
final class CaptureWriter: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    private let queue = DispatchQueue(label: "dev.viewfinder.original", qos: .userInitiated)
    private let store: OriginalStore
    private let ticket: OriginalTicket
    private let staged: () -> Void
    private let started: () -> Void
    private let finished: (Result<String, Error>) -> Void
    private var interrupted = false
    private var terminal = false
    private var received: Set<OriginalPart> = []
    var onThumbnail: ((Int64, CGImage) -> Void)?
    var calibration: CalibrationShot?
    private var photoTime: Double?
    var onTiming: ((CaptureMetrics.Event) -> Void)?

    init(format: PhotoFormat?, requiresAudio: Bool = true, requestID: Int64? = nil,
         expectedProfile: MovieProfile? = nil, expectedCodec: MovieCodec? = nil,
         expectedRotationDegrees: Double? = nil,
         store: OriginalStore = .shared, staged: @escaping () -> Void = {},
         started: @escaping () -> Void, finished: @escaping (Result<String, Error>) -> Void) throws {
        self.store = store
        self.ticket = try store.prepare(format: format, requiresAudio: requiresAudio, requestID: requestID,
                                        profile: expectedProfile.map { VideoExpectation($0, codec: expectedCodec) },
                                        expectedRotationDegrees: expectedRotationDegrees)
        self.staged = staged
        self.started = started
        self.finished = finished
    }

    var movieURL: URL { ticket.file(.mov, in: store.folder) }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        let timestamp = CaptureMetrics.now
        guard let id = ticket.requestID, resolvedSettings.uniqueID == id else { return }
        onTiming?(.callback(id, timestamp))
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let part: OriginalPart = photo.isRawPhoto ? .dng : ticket.parts.contains(.heic) ? .heic : .jpg
        if !photo.isRawPhoto, error == nil, let calibration,
           photo.resolvedSettings.uniqueID == ticket.requestID, photo.timestamp.isNumeric, photo.timestamp.epoch == 0,
           calibration.size == PhotoSize(photo.resolvedSettings.photoDimensions) {
            let time = photo.timestamp.seconds
            queue.async { [self] in if !terminal && photoTime == nil { photoTime = time } }
        }
        receive(part, requestID: photo.resolvedSettings.uniqueID, error: error) {
            photo.fileDataRepresentation()
        }
    }

    // Also used to replay out-of-order and repeated delegate events without camera hardware.
    func receive(_ part: OriginalPart, requestID: Int64, error: Error? = nil, bytes: @escaping () -> Data?) {
        queue.async { [self] in
            guard !terminal, ticket.accepts(requestID), ticket.parts.contains(part),
                  part != .mov, !received.contains(part) else { return }
            guard error == nil, let data = bytes() else { interrupted = true; return }
            do {
                try data.write(to: ticket.file(part, in: store.folder), options: .atomic)
                received.insert(part)
            } catch {
                interrupted = true
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                     duration: CMTime, photoDisplayTime: CMTime, resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        queue.async { [self] in
            guard !terminal, ticket.accepts(resolvedSettings.uniqueID) else { return }
            if error != nil || outputFileURL.standardizedFileURL != movieURL.standardizedFileURL {
                interrupted = true
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        complete(requestID: resolvedSettings.uniqueID, error: error)
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        queue.async { [self] in
            guard !terminal, fileURL.standardizedFileURL == movieURL.standardizedFileURL else { return }
            started()
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        complete(requestID: nil, error: outputFileURL.standardizedFileURL == movieURL.standardizedFileURL
                 ? error : CameraError("录像文件不符"))
    }

    func complete(requestID: Int64?, error: Error? = nil) {
        queue.async { [self] in
            guard !terminal, requestID == ticket.requestID || ticket.requestID == nil else { return }
            terminal = true
            let wasInterrupted = interrupted || error != nil
            staged()
            let probe = wasInterrupted ? nil : calibration
            let time = photoTime
            let preview: ((Int64, CGImage) -> Void)?
            if let probe {
                preview = { [onThumbnail] id, image in
                    onThumbnail?(id, image)
                    guard id == requestID else { return }
                    probe.compare(image, requestID: id, time: time)
                }
            } else { preview = onThumbnail }
            Task { [store, ticket, onTiming, finished] in
                do {
                    let result = try await store.finish(ticket, interrupted: wasInterrupted, onThumbnail: preview)
                    if let id = ticket.requestID {
                        onTiming?(.receipt(id, CaptureMetrics.now, result.status))
                    }
                    switch result.status {
                    case .saved, .recoverable: finished(.success(result.message))
                    case .partial, .failed: finished(.failure(CameraError(result.message)))
                    }
                } catch {
                    if let id = ticket.requestID {
                        onTiming?(.receipt(id, CaptureMetrics.now, .failed))
                    }
                    finished(.failure(CameraError("无法确认保存状态，请检查相册与「文件」中的 Originals")))
                }
            }
        }
    }
}
