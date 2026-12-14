import ARKit
import AVFoundation
import RealityKit
import SwiftUI

/// A separate preview. CameraView hands off the camera before presenting this screen.
struct PhotoPositionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var controller = PhotoPositionController()

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "viewfinder")
                Text("三维机位").font(.headline)
                Text("独立预览").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("返回拍照") {
                    controller.stop()
                    dismiss()
                }.frame(minHeight: 44)
            }.padding(.horizontal, 16)
            if controller.available && phase == .active {
                GeometryReader { proxy in
                    PositionSurface(controller: controller)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .contentShape(Rectangle())
                        .onTapGesture { point in controller.select(point, size: proxy.size) }
                        .overlay { overlay(size: proxy.size).allowsHitTesting(false) }
                        .clipped()
                }
            } else {
                Spacer()
                Image(systemName: "camera").font(.largeTitle)
                Text("需要已授权的后摄和可用的 LiDAR 场景深度。")
                    .multilineTextAlignment(.center).padding()
                Spacer()
            }
            if controller.available {
                HStack {
                    Picker("水平落点", selection: $controller.goal) {
                        ForEach(FramingTarget.allCases) { target in
                            Text(target.rawValue).tag(target)
                        }
                    }.pickerStyle(.segmented).frame(maxWidth: 340)
                    Button("重选") { controller.clear() }.frame(minWidth: 51, minHeight: 44)
                }.padding(.horizontal)
                Text("保持朝向，只参考水平位置。返回后按实际画幅确认。")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white).tint(.mint)
        .preferredColorScheme(.dark)
        .task(id: phase) {
            guard phase == .active, controller.available else { controller.stop(); return }
            while !Task.isCancelled {
                controller.update()
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            }
        }
        .onDisappear { controller.stop() }
    }

    private func overlay(size: CGSize) -> some View {
        ZStack(alignment: .bottom) {
            Path { p in
                let x = size.width * controller.goal.x
                p.move(to: .init(x: x, y: 0))
                p.addLine(to: .init(x: x, y: size.height))
            }
            .stroke(.cyan, style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
            .shadow(color: .black, radius: 2)
            if let point = controller.point, controller.viewport == size {
                Image(systemName: "scope")
                    .font(.title).foregroundStyle(.white).shadow(color: .black, radius: 2)
                    .position(x: point.x * size.width, y: point.y * size.height)
            }
            HStack(spacing: 8) {
                if let symbol = controller.symbol { Image(systemName: symbol).foregroundStyle(.mint) }
                Text(controller.message).font(.subheadline.bold()).multilineTextAlignment(.center)
            }.padding(.horizontal, 14).padding(.vertical, 9)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18))
                .padding(10)
        }
    }
}

private struct PositionSurface: UIViewRepresentable {
    let controller: PhotoPositionController

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        controller.start(view)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
    static func dismantleUIView(_ uiView: ARView, coordinator: ()) { uiView.session.pause() }
}

@MainActor
private final class PhotoPositionController: ObservableObject {
    private typealias Geometry = PhotoPositionGeometry

    // No camera buffers or depth maps are retained. Pose references never cross a session.
    private struct Anchor {
        let world: SIMD3<Float>
        let texture: [Float]
        let orientation: UIInterfaceOrientation
        let viewport: CGSize
    }

    @Published var goal = FramingTarget.center {
        didSet { stability = .init(); symbol = nil; message = anchor == nil ? Self.prompt : "正在核对新落点" }
    }
    @Published private(set) var message = "正在定位 · 请缓慢扫过有纹理的固定表面"
    @Published private(set) var symbol: String?
    @Published private(set) var point: CGPoint?
    @Published private(set) var viewport = CGSize.zero
    private static let prompt = "点选近处静止的建筑细节，避开反光和轮廓边缘"
    private weak var surface: ARView?
    private var anchor: Anchor?
    private var stability = PhotoPositionStability()
    private var previous: TimeInterval?
    private var activeSince = 0.0
    private var waitingForTracking = true
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var available: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized &&
        ARWorldTrackingConfiguration.isSupported &&
        ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }

    func start(_ view: ARView) {
        guard available else { return }
        surface?.session.pause()
        surface = view
        previous = nil
        activeSince = now
        waitingForTracking = true
        anchor = nil
        stability = .init()
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.frameSemantics = .sceneDepth
        configuration.providesAudioData = false
        view.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    func stop() {
        surface?.session.pause()
        surface = nil
        previous = nil
        clear("正在重新定位")
    }

    func clear(_ reason: String? = nil) {
        point = nil
        symbol = nil
        stability = .init()
        anchor = nil
        let next = reason ?? Self.prompt
        if message != next { message = next }
    }

    func select(_ point: CGPoint, size: CGSize) {
        guard let view = surface, size == view.bounds.size, size.width > 0, size.height > 0 else { return }
        clear()
        update(tap: .init(x: point.x / size.width, y: point.y / size.height))
    }

    func update(tap: CGPoint? = nil) {
        guard let view = surface, let scene = view.window?.windowScene else { return }
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        guard let frame = view.session.currentFrame, Geometry.fresh(frame.timestamp, now: now),
              frame.timestamp >= activeSince else {
            waitingForTracking = true
            clear(now - activeSince > 3 ? "未获得实时画面，请返回拍照后重试" : "正在获取相机画面")
            return
        }
        let orientation: UIInterfaceOrientation
        if #available(iOS 26, *) { orientation = scene.effectiveGeometry.interfaceOrientation }
        else { orientation = scene.interfaceOrientation }
        if let anchor, anchor.orientation != orientation || anchor.viewport != size {
            clear("方向已改变，请重选静止细节")
        }
        guard case .normal = frame.camera.trackingState, orientation != .unknown else {
            waitingForTracking = true
            clear("定位不稳定 · 缓慢扫过有纹理的表面后重选")
            return
        }
        if let previous, tap == nil {
            if frame.timestamp == previous { return }
            if frame.timestamp < previous || frame.timestamp - previous > 0.2 {
                self.previous = frame.timestamp
                clear("定位间断，请重新点选")
                return
            }
        }
        previous = frame.timestamp
        if waitingForTracking {
            waitingForTracking = false
            message = Self.prompt
        }
        guard tap != nil || anchor != nil else { return }

        let transform: CGAffineTransform
        if #available(iOS 27.0, *) {
            guard let rotation = view.session.viewRotationAngle, rotation.isFinite else {
                clear("等待画面转正后重新点选"); return
            }
            transform = frame.displayTransform(viewRotationAngle: rotation, viewportSize: size)
        } else {
            transform = frame.displayTransform(for: orientation, viewportSize: size)
        }
        let camera = frame.camera
        guard let geometry = Geometry(k: camera.intrinsics, pose: camera.transform,
                                      image: camera.imageResolution, display: transform),
              let depth = frame.sceneDepth else { clear("没有可靠深度，请选择近处表面"); return }
        if let tap {
            guard let uv = geometry.sensor(tap), let z = Self.depth(depth, at: uv),
                  let world = geometry.world(tap, depth: z),
                  let texture = Self.texture(frame.capturedImage, at: uv) else {
                clear("深度或纹理不足，请选择近处清晰的固定细节"); return
            }
            anchor = Anchor(world: world, texture: texture, orientation: orientation, viewport: size)
        }

        guard let selected = anchor, let sample = geometry.project(selected.world),
              let uv = geometry.sensor(sample.location), let z = Self.depth(depth, at: uv),
              let projected = view.project(selected.world),
              Geometry.consistent(projected: sample.location,
                                  rendered: CGPoint(x: projected.x / size.width, y: projected.y / size.height),
                                  expectedDepth: sample.depth, observedDepth: z),
              let texture = Self.texture(frame.capturedImage, at: uv),
              zip(selected.texture, texture).reduce(Float(0), { $0 + $1.0 * $1.1 }) > 0.72,
              Geometry.fresh(frame.timestamp, now: now) else {
            clear("无法确认原位置，请重新点选"); return
        }

        viewport = size
        point = sample.location
        let candidate = geometry.shift(for: selected.world, targetX: goal.x)
        switch stability.check(candidate, at: frame.timestamp, now: now) {
        case .left: symbol = "arrow.left"; message = "机位向左微调 · 留意周围环境"
        case .right: symbol = "arrow.right"; message = "机位向右微调 · 留意周围环境"
        case .centered: symbol = "checkmark.circle"; message = "已在目标线上 · 返回拍照确认"
        case nil:
            symbol = nil
            message = candidate == nil ? "请保持手机水平" : "正在核对深度与位置"
        }
    }

    private static func depth(_ input: ARDepthData, at p: CGPoint) -> Float? {
        let values = input.depthMap
        let w = CVPixelBufferGetWidth(values), h = CVPixelBufferGetHeight(values)
        guard let confidence = input.confidenceMap,
              CVPixelBufferGetPixelFormatType(values) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferGetWidth(confidence) == w, CVPixelBufferGetHeight(confidence) == h,
              Geometry.unit.contains(p) else { return nil }
        let x = Int(p.x * CGFloat(w)), y = Int(p.y * CGFloat(h))
        guard x >= 1, y >= 1, x + 1 < w, y + 1 < h,
              CVPixelBufferLockBaseAddress(values, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(values, .readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
        guard let a = CVPixelBufferGetBaseAddress(values), let b = CVPixelBufferGetBaseAddress(confidence) else {
            return nil
        }
        var samples: [Float?] = []
        for row in (y-1)...(y+1) {
            let depths = a.advanced(by: row * CVPixelBufferGetBytesPerRow(values)).assumingMemoryBound(to: Float.self)
            let levels = b.advanced(by: row * CVPixelBufferGetBytesPerRow(confidence)).assumingMemoryBound(to: UInt8.self)
            for col in (x-1)...(x+1) {
                samples.append(Int(levels[col]) == ARConfidenceLevel.high.rawValue ? depths[col] : nil)
            }
        }
        return Geometry.neighborhood(samples)
    }

    /// A weak, ambiguous or changed patch must never carry a stale world-space hint.
    private static func texture(_ buffer: CVPixelBuffer, at p: CGPoint) -> [Float]? {
        let type = CVPixelBufferGetPixelFormatType(buffer)
        guard type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
              type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(buffer) == 2, Geometry.unit.contains(p) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let x = Int(p.x * CGFloat(w)), y = Int(p.y * CGFloat(h)), step = max(2, w / 320)
        let margin = 5 * step
        guard x >= margin, y >= margin, x + margin < w, y + margin < h,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var signature = [Float]()
        for dy in -4...4 {
            for dx in -4...4 {
                let i = (y + dy * step) * row + x + dx * step
                let sum = Int(bytes[i]) + Int(bytes[i+1]) + Int(bytes[i+row]) + Int(bytes[i+row+1])
                signature.append(Float(sum) / 4)
            }
        }
        let mean = signature.reduce(0, +) / Float(signature.count)
        let centered = signature.map { $0 - mean }
        let norm = sqrt(centered.reduce(0) { $0 + $1 * $1 })
        guard norm > 9 * 10 else { return nil }
        return centered.map { $0 / norm }
    }
}
