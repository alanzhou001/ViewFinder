#if DEBUG
import ARKit
import AVFoundation
import CoreImage
import SwiftUI

private struct LabFormat {
    let raw: ARConfiguration.VideoFormat
    var profile: MovieProfile {
        MovieProfile(width: Int(raw.imageResolution.width), height: Int(raw.imageResolution.height),
                     fps: raw.framesPerSecond, color: .standard)
    }
    var label: String { "\(profile.width) × \(profile.height) · \(profile.fps) fps" }
}

private struct LabState {
    var running = false
    var recording = false
    var finishing = false
    var tracking = false
    var losses = 0
    var ready = false
    var trial = ScaleTrials()
    var message = "仅供真机实验。需要相机授权，有声试录还需要麦克风授权。"
    var receipt = ""
    var preview: CGImage?
}

@MainActor
private final class FinalizationTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    init() {
        task = UIApplication.shared.beginBackgroundTask(withName: "保留实验原片") { [weak self] in self?.end() }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/// All ARKit operations and writer callbacks share a serial queue. Only immutable
/// snapshots and a downsampled preview go to the main thread.
private final class LabController: NSObject, ObservableObject, ARSessionDelegate {
    @Published private(set) var display = LabState()
    @Published var selection = 0
    let formats: [LabFormat] = {
        guard ARWorldTrackingConfiguration.isSupported else { return [] }
        var seen = Set<String>()
        return ARWorldTrackingConfiguration.supportedVideoFormats
            .filter { $0.captureDevicePosition == .back && $0.captureDeviceType == .builtInWideAngleCamera }
            .map(LabFormat.init)
            .filter { seen.insert($0.label).inserted }
            .sorted { $0.profile.isBaseline && !$1.profile.isBaseline }
    }()

    private let queue = DispatchQueue(label: "ViewFinder.SpatialLab")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var session: ARSession?
    private var configuration: ARWorldTrackingConfiguration?
    private var state = LabState()
    private var movie: SpatialMovie?
    private var lastFrame = 0.0
    private var lastPreview = 0.0

    private func publish() {
        let snapshot = state
        DispatchQueue.main.async { self.display = snapshot }
    }

    func start(_ index: Int) {
        queue.async { [self] in
            guard session == nil, !state.finishing, formats.indices.contains(index) else { return }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                state.message = "请先在主相机授权相机。"
                return publish()
            }
            let config = ARWorldTrackingConfiguration()
            config.videoFormat = formats[index].raw
            config.planeDetection = [.horizontal]
            config.providesAudioData = false
            configuration = config
            let active = ARSession()
            active.delegateQueue = queue
            active.delegate = self
            session = active
            state.trial = ScaleTrials()
            state.running = true
            state.losses = 0
            state.message = "确认水平面是实测地面后，再标记起终点。"
            lastFrame = CACurrentMediaTime()
            active.run(config, options: [.resetTracking, .removeExistingAnchors])
            publish()
            monitor(active)
        }
    }

    private func monitor(_ active: ARSession) {
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self, weak active] in
            guard let self, let active, self.session === active else { return }
            let gap = CACurrentMediaTime() - self.lastFrame
            if gap > 3 {
                self.halt("相机帧中断，实验已停止")
                return
            }
            if gap > 0.2 && self.state.tracking {
                self.invalidateTracking()
                self.publish()
            }
            self.monitor(active)
        }
    }

    private func invalidateTracking() {
        if state.tracking { state.losses += 1 }
        state.trial.invalidate()
        state.tracking = false
        state.ready = false
        state.preview = nil
    }

    func mark() {
        queue.async { [self] in
            guard session != nil, movie == nil, !state.finishing else { return }
            state.trial.mark(at: CACurrentMediaTime())
            publish()
        }
    }

    func startMovie(_ orientation: UIInterfaceOrientation) {
        queue.async { [self] in
            guard movie == nil, !state.finishing, let session, let configuration,
                  !state.trial.measuring, state.tracking else { return }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                  AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                state.message = "请先在主相机授权相机与麦克风。"
                return publish()
            }
            do {
                let profile = LabFormat(raw: configuration.videoFormat).profile
                guard let source = session.currentFrame?.capturedImage else {
                    throw CameraError("未取得可核验的相机帧")
                }
                let trial = try SpatialMovie.open(profile: profile, orientation: orientation, source: source)
                movie = trial
                state.recording = true
                state.message = "等待音视频首帧"
                state.receipt = ""
                configuration.providesAudioData = true
                session.run(configuration)
                queue.asyncAfter(deadline: .now() + 3) { [weak self, weak trial] in
                    guard let self, let trial, self.movie === trial, trial.clock.firstAudio == nil else { return }
                    self.halt("未收到同步音频，实验已停止")
                }
            } catch {
                state.message = error.localizedDescription
            }
            publish()
        }
    }

    func stopMovie() {
        queue.async { [self] in
            guard movie != nil else { return }
            if let configuration {
                configuration.providesAudioData = false
                session?.run(configuration)
            }
            finish(interrupted: false)
            state.message = "已停止试录"
            publish()
        }
    }

    private func finish(interrupted: Bool) {
        guard let movie else { return }
        self.movie = nil
        state.recording = false
        state.finishing = true
        DispatchQueue.main.async {
            let background = FinalizationTime()
            self.queue.async {
                movie.finish(interrupted: interrupted) { message in
                    self.queue.async {
                        self.state.finishing = false
                        self.state.receipt = message
                        self.publish()
                        DispatchQueue.main.async { background.end() }
                    }
                }
            }
        }
    }

    func stop(completion: (() -> Void)? = nil) {
        queue.async { [self] in
            if session != nil { halt("实验已停止", intentional: true) }
            if let completion { DispatchQueue.main.async { completion() } }
        }
    }

    private func halt(_ reason: String, intentional: Bool = false) {
        session?.delegate = nil
        session?.pause()
        session = nil
        configuration = nil
        if intentional { state.tracking = false }
        invalidateTracking()
        state.running = false
        state.message = reason
        finish(interrupted: true)
        publish()
    }

    func sessionWasInterrupted(_ session: ARSession) {
        if self.session === session { halt("系统中断，实验已停止") }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        if self.session === session { halt(error.localizedDescription) }
    }

    func session(_ session: ARSession, didOutputAudioSampleBuffer audioSampleBuffer: CMSampleBuffer) {
        guard self.session === session, let movie else { return }
        do {
            let waiting = movie.clock.firstAudio == nil
            try movie.append(sound: audioSampleBuffer)
            if waiting && movie.clock.firstAudio != nil {
                state.message = "正在试录 · 请人工核验原片声画同步和测试门隔离"
                publish()
            }
        } catch { halt(error.localizedDescription) }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard self.session === session else { return }
        lastFrame = CACurrentMediaTime()
        do { try movie?.append(image: frame.capturedImage, time: frame.timestamp) }
        catch { return halt(error.localizedDescription) }

        let wasTracking = state.tracking
        if case .normal = frame.camera.trackingState, (0...0.2).contains(lastFrame - frame.timestamp) {
            let p = frame.camera.transform.columns.3
            let horizontal = frame.anchors.contains {
                guard let plane = $0 as? ARPlaneAnchor else { return false }
                return plane.alignment == .horizontal && plane.transform.columns.3.y < p.y
            }
            state.tracking = true
            state.trial.observe(point: [Double(p.x), Double(p.y), Double(p.z)],
                                time: frame.timestamp, horizontalPlane: horizontal)
            state.ready = state.trial.ready(at: lastFrame)
        } else {
            invalidateTracking()
        }
        if lastFrame - lastPreview >= 0.12 {
            lastPreview = lastFrame
            let raw = CIImage(cvPixelBuffer: frame.capturedImage)
            let scale = min(1, 640 / raw.extent.width)
            let image = raw.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            state.preview = context.createCGImage(image, from: image.extent)
            publish()
        } else if wasTracking != state.tracking {
            publish()
        }
    }
}

struct SpatialLabView: View {
    @StateObject private var lab = LabController()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    private var orientation: UIInterfaceOrientation {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        if #available(iOS 26, *) { return scene?.effectiveGeometry.interfaceOrientation ?? .unknown }
        return scene?.interfaceOrientation ?? .unknown
    }

    private var imageOrientation: Image.Orientation {
        switch orientation {
        case .landscapeRight: return .up
        case .landscapeLeft: return .down
        case .portraitUpsideDown: return .left
        default: return .right
        }
    }

    var body: some View {
        let state = lab.display
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    NavigationLink {
                        SyntheticRunView()
                    } label: {
                        Label("合成三门回放 · 无需设备", systemImage: "play.rectangle")
                    }
                    .disabled(state.running || state.finishing)
                    Divider()
                    if lab.formats.isEmpty {
                        Text("本机没有可用于实验的 AR 后置广角配置。")
                    } else {
                        Picker("后置广角", selection: $lab.selection) {
                            ForEach(lab.formats.indices, id: \.self) { i in
                                Text(lab.formats[i].label).tag(i)
                            }
                        }.disabled(state.running || state.finishing)
                        if lab.formats.first?.profile.isBaseline == false {
                            Text("AR 未提供主摄 1080p 30 fps 基准组合。请确认上方实验规格。")
                        }
                        Text("A06 · H.264 SDR + AAC，按开始时的界面方向保存。需要留存预览时，请先开启系统录屏再启动定位。")
                        if state.running {
                            ZStack {
                                Color.black
                                if let image = state.preview {
                                    Image(decorative: image, scale: 1, orientation: imageOrientation)
                                        .resizable().scaledToFit()
                                        .overlay {
                                            if state.tracking {
                                                Rectangle().stroke(.cyan, lineWidth: 6).padding(36)
                                                    .overlay { Text("TEST · 预览测试门").bold().foregroundStyle(.black).background(.cyan) }
                                            }
                                        }
                                }
                            }.frame(height: 270)
                            Text(!state.tracking ? "定位不可用 · 不接受测量" :
                                  state.ready ? "定位正常 · 已见水平面" : "等待有效水平面和新帧")
                            Text("A05 · 预先在同一平地标记 4 米两端。核对地面后，将镜头中心分别对准标记上方，重复三次。")
                            Button(state.trial.measuring ? "标记终点" : "标记起点") { lab.mark() }
                                .disabled(!state.ready || state.recording || state.finishing)
                        }
                        Text("四米水平跨度误差 · 有效 \(state.trial.errors.count) 次，作废 \(state.trial.invalid) 次，定位中断 \(state.losses) 次")
                        Text("仅比较起终点的水平间距。跨度相同也可能存在横向偏移，不能据此判定实际终点误差达标。")
                            .foregroundStyle(.secondary)
                        ForEach(state.trial.errors.indices, id: \.self) { i in
                            Text(String(format: "第 %d 次  %+.1f cm", i + 1, state.trial.errors[i] * 100))
                        }
                    }
                    Text(state.message)
                    if !state.receipt.isEmpty { Text(state.receipt).textSelection(.enabled) }
                    Text("仅为内部测量报告。重复启动会清空测量。试录经回读后保存至相册或本地暂存。")
                        .foregroundStyle(.secondary)
                }.font(.subheadline).padding()
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    if state.recording {
                        Button("停止试录") { lab.stopMovie() }.tint(.red)
                    } else if state.finishing {
                        ProgressView("正在回读试录")
                    } else if state.running {
                        Button("停止定位") { lab.stop() }
                        Button("开始有声试录") { lab.startMovie(orientation) }
                            .disabled(!state.tracking || state.trial.measuring)
                    } else if !lab.formats.isEmpty {
                        Button("启动定位") { lab.start(lab.selection) }
                    }
                }.buttonStyle(.borderedProminent).padding()
            }
            .navigationTitle("空间实验 · Debug")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("退出") { lab.stop { dismiss() } }
                }
            }
        }
        .onChange(of: phase) { _, next in if next != .active { lab.stop() } }
        .onDisappear { lab.stop() }
        .interactiveDismissDisabled()
    }
}
#endif
