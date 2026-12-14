import AVFoundation
import Photos

enum OriginalStatus: String, Codable {
    case saved, partial, recoverable, failed
}

struct OriginalRecord: Identifiable {
    let id: UUID
    let date: Date
    let title: String
    let message: String
    let status: OriginalStatus
    let files: [URL]
    let canRetry: Bool
    let receiptUncertain: Bool
    var readback: [String] = []
}

enum OriginalPart: String, Codable {
    case jpg, heic, dng, mov
}

/// Relative names survive a new application container on update. Only the capture
/// ID and the expected extensions may select files for export, import or cleanup.
struct OriginalTicket: Codable {
    let id: UUID
    let session: UUID
    let date: Date
    let title: String
    let requestID: Int64?
    let parts: [OriginalPart]
    let requiresAudio: Bool
    let profile: VideoExpectation?
    let expectedRotationDegrees: Double?

    func file(_ part: OriginalPart, in folder: URL) -> URL {
        folder.appendingPathComponent("VF_\(id.uuidString)").appendingPathExtension(part.rawValue)
    }

    func accepts(_ uniqueID: Int64) -> Bool {
        requestID == nil || requestID == uniqueID
    }
}

struct OriginalResource {
    let type: PHAssetResourceType
    let url: URL
}

protocol OriginalLibrary {
    var allowsAdding: Bool { get }
    func add(_ resources: [OriginalResource]) async throws
}

private struct SystemOriginalLibrary: OriginalLibrary {
    var allowsAdding: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .authorized || status == .limited
    }

    func add(_ resources: [OriginalResource]) async throws {
        guard allowsAdding else { throw CameraError("未获相册添加权限") }
        try await PHPhotoLibrary.shared().performChanges {
            let asset = PHAssetCreationRequest.forAsset()
            for resource in resources {
                asset.addResource(with: resource.type, fileURL: resource.url, options: nil)
            }
        }
    }
}

// Documents is visible to Files. Never import a replacement on retry or delete
// a newly edited file while cleaning up a previous PhotoKit transaction.
private struct OriginalStamp: Codable, Equatable {
    let size: Int
    let modified: Date
    let inode: UInt64

    init?(_ url: URL) {
        guard OriginalInspection.isRegular(url),
              let values = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = values[.size] as? NSNumber,
              let modified = values[.modificationDate] as? Date,
              let inode = values[.systemFileNumber] as? NSNumber else { return nil }
        self.size = size.intValue
        self.modified = modified
        self.inode = inode.uint64Value
    }
}

private struct OriginalManifest: Codable {
    enum Phase: String, Codable {
        case capturing, pending, submitting, saved, partial, failed
    }
    let ticket: OriginalTicket
    var phase = Phase.capturing
    var detail = ""
    var readable: [OriginalPart] = []
    var readback: [String] = []
    var stamps: [OriginalPart: OriginalStamp] = [:]
    // An interrupted or rejected transaction may be the only remaining copy
    // if the user changed Documents while PhotoKit was working.
    var snapshots: [OriginalPart: OriginalStamp]?
}

/// One atomic manifest per shutter. The submitting phase must reach disk before
/// PhotoKit runs. If a process dies there, add-only access cannot settle the receipt.
actor OriginalStore {
    static let shared = OriginalStore(
        folder: URL.documentsDirectory.appending(path: "Originals", directoryHint: .isDirectory),
        manifests: URL.applicationSupportDirectory.appending(path: "CaptureReceipts", directoryHint: .isDirectory),
        library: SystemOriginalLibrary()
    )

    nonisolated let folder: URL
    private nonisolated let manifests: URL
    private nonisolated let session = UUID()
    private let library: any OriginalLibrary
    private let copyForImport: (URL, URL) throws -> Void
    private var busy: Set<UUID> = []
    private var unpersisted: [UUID: OriginalManifest] = [:]

    init(folder: URL, manifests: URL, library: any OriginalLibrary,
         copyForImport: @escaping (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }) {
        self.folder = folder
        self.manifests = manifests
        self.library = library
        self.copyForImport = copyForImport
    }

    // Persist intent before starting the camera. No media processing on the session queue.
    nonisolated func prepare(format: PhotoFormat?, requiresAudio: Bool = true, requestID: Int64? = nil,
                             profile: VideoExpectation? = nil, expectedRotationDegrees: Double? = nil) throws -> OriginalTicket {
        var parts: [OriginalPart] = []
        if let format {
            if let codec = format.processedCodec { parts.append(codec == .hevc ? .heic : .jpg) }
            if format.hasRAW { parts.append(.dng) }
            if format.isLive { parts.append(.mov) }
        } else {
            parts = [.mov]
        }
        let ticket = OriginalTicket(id: UUID(), session: session, date: Date(),
                                    title: format?.title ?? (requiresAudio ? "有声视频" : "静音视频"),
                                    requestID: requestID, parts: parts,
                                    requiresAudio: requiresAudio, profile: profile,
                                    expectedRotationDegrees: expectedRotationDegrees)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: manifests, withIntermediateDirectories: true)
            try write(OriginalManifest(ticket: ticket))
        } catch {
            throw CameraError("无法准备原片暂存，请检查可用空间")
        }
        return ticket
    }

    private nonisolated func manifestURL(_ id: UUID) -> URL {
        manifests.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    private nonisolated func write(_ manifest: OriginalManifest) throws {
        try JSONEncoder().encode(manifest).write(to: manifestURL(manifest.ticket.id), options: .atomic)
    }

    private func read(_ id: UUID) throws -> OriginalManifest {
        if let entry = unpersisted[id] { return entry }
        let entry = try JSONDecoder().decode(OriginalManifest.self, from: Data(contentsOf: manifestURL(id)))
        guard entry.ticket.id == id else { throw CameraError("拍摄编号不符") }
        return entry
    }

    private func record(_ entry: OriginalManifest) -> OriginalRecord {
        let ticket = entry.ticket
        let files = entry.readable.compactMap { part -> URL? in
            let url = ticket.file(part, in: folder)
            if let stamp = entry.stamps[part], stamp == OriginalStamp(url) { return url }
            let snapshot = ticket.file(part, in: manifests)
            guard let stamp = entry.snapshots?[part], stamp == OriginalStamp(snapshot) else { return nil }
            return snapshot
        }
        let status: OriginalStatus
        var detail = entry.detail
        switch entry.phase {
        case .saved: status = .saved
        case .partial, .pending:
            if files.count != entry.readable.count {
                status = files.isEmpty ? .failed : .partial
                detail = "暂存原件已更改或缺失，请检查「文件」"
            } else {
                status = entry.phase == .partial ? .partial : .recoverable
            }
        case .capturing, .failed: status = .failed
        case .submitting:
            status = .recoverable
            detail = "相册回执未确认，请先核对相册。为防重复已停止重试"
        }
        return OriginalRecord(id: ticket.id, date: ticket.date, title: ticket.title, message: detail,
                              status: status, files: files, canRetry: entry.phase == .pending && status == .recoverable,
                              receiptUncertain: entry.phase == .submitting, readback: entry.readback)
    }

    func history() async throws -> [OriginalRecord] {
        guard FileManager.default.fileExists(atPath: manifests.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: manifests, includingPropertiesForKeys: nil)
        var results: [OriginalRecord] = []
        for url in urls where url.pathExtension == "json" {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  !busy.contains(id) else { continue }
            guard let entry = try? read(id) else {
                results.append(OriginalRecord(id: id, date: .distantPast, title: "原片清单",
                                              message: "清单不可读，请检查「文件」中的 Originals 和相册",
                                              status: .failed, files: [], canRetry: false, receiptUncertain: true))
                continue
            }
            if entry.phase == .capturing {
                guard entry.ticket.session != session else { continue }
                // Relaunch: inspect leftovers, never submit a recovered job automatically.
                results.append(try await verify(entry, interrupted: false, submit: false))
            } else {
                results.append(record(entry))
            }
        }
        return results.sorted { $0.date > $1.date }
    }

    func finish(_ ticket: OriginalTicket, interrupted: Bool = false,
                onThumbnail: ((Int64, CGImage) -> Void)? = nil) async throws -> OriginalRecord {
        let entry = try read(ticket.id)
        guard entry.phase == .capturing, entry.ticket.session == session else { return record(entry) }
        return try await verify(entry, interrupted: interrupted, submit: true, onThumbnail: onThumbnail)
    }

    func retry(_ id: UUID) async throws -> OriginalRecord {
        let entry = try read(id)
        guard entry.phase == .pending else { return record(entry) }
        return try await verify(entry, interrupted: false, submit: true)
    }

    private func cleanup(_ entry: OriginalManifest) {
        for part in entry.ticket.parts {
            let file = entry.ticket.file(part, in: folder)
            let unchanged = entry.stamps[part].map { OriginalStamp(file) == $0 } ?? false
            let snapshot = entry.ticket.file(part, in: manifests)
            if let stamp = entry.snapshots?[part], OriginalStamp(snapshot) == stamp,
               unchanged || entry.phase == .saved {
                try? FileManager.default.removeItem(at: snapshot)
            }
            if entry.phase == .saved, unchanged, OriginalStamp(file) == entry.stamps[part] {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func verify(_ source: OriginalManifest, interrupted: Bool, submit: Bool,
                        onThumbnail: ((Int64, CGImage) -> Void)? = nil) async throws -> OriginalRecord {
        let ticket = source.ticket
        guard busy.insert(ticket.id).inserted else { throw CameraError("原片正在处理") }
        defer { busy.remove(ticket.id) }
        var entry = source
        entry.readable = []
        entry.readback = []
        entry.stamps = [:]
        entry.snapshots = [:]
        let wantsImport = submit && !interrupted && library.allowsAdding
        var snapshotFailed = false
        var submitted: OriginalManifest?
        var issues: [String] = []
        for part in ticket.parts {
            let file = ticket.file(part, in: folder)
            let snapshot = ticket.file(part, in: manifests)
            do {
                if let previous = source.snapshots?[part], OriginalStamp(snapshot) == previous {
                    entry.snapshots?[part] = previous
                    entry.stamps[part] = source.stamps[part]
                } else {
                    guard let stamp = OriginalStamp(file) else { throw CameraError("暂存文件不可用") }
                    if let prior = source.stamps[part], prior != stamp {
                        issues.append("暂存原件已更改，请检查「文件」")
                        continue
                    }
                    entry.stamps[part] = stamp
                    if wantsImport && !snapshotFailed {
                        // Inspect the private copy and submit that same URL. Files
                        // can replace the public path during an async PhotoKit call.
                        do {
                            try copyForImport(file, snapshot)
                            guard let copy = OriginalStamp(snapshot), copy.size == stamp.size,
                                  copy.inode != stamp.inode, OriginalStamp(file) == stamp else {
                                throw CameraError("暂存原件已变化")
                            }
                            entry.snapshots?[part] = copy
                        } catch {
                            snapshotFailed = true
                            if OriginalStamp(file) == stamp { try? FileManager.default.removeItem(at: snapshot) }
                        }
                    }
                }
                let checked = entry.snapshots?[part] == nil ? file : snapshot
                let result = try await OriginalInspection.check(checked, part: part, ticket: ticket)
                guard OriginalStamp(checked) == (entry.snapshots?[part] ?? entry.stamps[part]) else {
                    throw CameraError("回读时文件已更改")
                }
                if let mismatch = result.mismatch { issues.append(mismatch) }
                entry.readback.append(result.summary)
                if part == ticket.parts.first, let id = ticket.requestID, let image = result.thumbnail,
                   let onThumbnail, result.mismatch == nil {
                    DispatchQueue.global(qos: .utility).async { onThumbnail(id, image) }
                }
                entry.readable.append(part)
            } catch {
                issues.append("\(part.rawValue.uppercased()) 缺失或无法解码")
            }
        }
        if interrupted { issues.append("采集未正常完成") }
        if !issues.isEmpty {
            entry.phase = entry.readable.isEmpty ? .failed : .partial
            entry.detail = issues.joined(separator: "，") + (entry.readable.isEmpty ? "。请检查原件" : "。可读部分保留在本机")
        } else if snapshotFailed {
            entry.phase = .pending
            entry.detail = "无法准备相册副本，请检查可用空间后重试。原片已留在本机"
        } else if !wantsImport || !library.allowsAdding {
            entry.phase = .pending
            entry.detail = (submit ? "未获相册添加权限" : "拍摄后应用退出") + "，原片已留在本机，可重试"
        } else {
            entry.phase = .submitting
            do {
                try write(entry)
                submitted = entry
                unpersisted[ticket.id] = nil
            } catch {
                // No intent could be persisted, so PhotoKit must not run.
                entry.phase = .pending
                entry.detail = "相册提交记录未写入，请释放空间后重试"
                cleanup(entry)
                unpersisted[ticket.id] = entry
                return record(entry)
            }
            let resources = ticket.parts.map { part -> OriginalResource in
                let type: PHAssetResourceType
                switch part {
                case .mov: type = ticket.parts.count == 1 ? .video : .pairedVideo
                case .dng: type = ticket.parts.count == 1 ? .photo : .alternatePhoto
                default: type = .photo
                }
                return OriginalResource(type: type, url: ticket.file(part, in: manifests))
            }
            do {
                try await library.add(resources)
                entry.phase = .saved
                entry.detail = "已保存到相册"
            } catch {
                entry.phase = .pending
                entry.detail = "相册写入失败，原片已留在本机，可重试"
            }
        }
        // If receipt persistence fails, the submitting marker remains and every
        // staged byte survives. A cleanup failure can never trigger a new import.
        do {
            try write(entry)
            unpersisted[ticket.id] = nil
        } catch {
            if let submitted { return record(submitted) }
            unpersisted[ticket.id] = entry
        }
        cleanup(entry)
        return record(entry)
    }
}
