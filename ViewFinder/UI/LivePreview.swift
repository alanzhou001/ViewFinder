import AVFoundation
import SwiftUI

private final class PreviewSurface: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var orientationChanged: ((UIInterfaceOrientation) -> Void)?
    private var orientation = UIInterfaceOrientation.unknown
    private var observingRotation = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
        if observingRotation {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            observingRotation = false
        }
        guard window != nil else { return }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        observingRotation = true
        NotificationCenter.default.addObserver(self, selector: #selector(refreshLayout),
                                               name: UIDevice.orientationDidChangeNotification, object: nil)
        setNeedsLayout()
    }

    @objc private func refreshLayout() {
        // A 180 degree turn can leave the bounds unchanged.
        DispatchQueue.main.async { [weak self] in
            self?.setNeedsLayout()
            self?.window?.rootViewController?.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                self?.setNeedsLayout()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshInterfaceOrientation()
    }

    func refreshInterfaceOrientation() {
        guard let scene = window?.windowScene else { return }
        let value: UIInterfaceOrientation
        if #available(iOS 26.0, *) { value = scene.effectiveGeometry.interfaceOrientation }
        else { value = scene.interfaceOrientation }
        guard value != orientation else { return }
        orientation = value
        orientationChanged?(value)
    }
}

private struct LivePreview: UIViewRepresentable {
    let camera: CameraController
    let angle: CGFloat
    let mirrored: Bool
    let active: Bool

    func makeUIView(context: Context) -> PreviewSurface {
        let view = PreviewSurface()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = camera.session
        camera.bindPreviewLayer(view.preview)
        view.orientationChanged = { [weak camera] value in camera?.setOrientation(value) }
        return view
    }

    func updateUIView(_ uiView: PreviewSurface, context: Context) {
        uiView.refreshInterfaceOrientation()
        guard active, let link = uiView.preview.connection else { return }
        if link.isVideoRotationAngleSupported(angle), link.videoRotationAngle != angle {
            link.videoRotationAngle = angle
        }
        if link.isVideoMirroringSupported {
            link.automaticallyAdjustsVideoMirroring = false
            link.isVideoMirrored = mirrored
        }
    }
}

struct ViewfinderFeed: View {
    let camera: CameraController
    let guide: GuideController
    let grid: Bool
    let diagnostic: Bool
    let select: (CGPoint) -> Void
    @GestureState private var pinch: Pinch?
    private struct Pinch {
        let version: UInt64
        var scale: Double
    }

    var body: some View {
        let state = camera.state
        let mirror = state.lens?.isFront == true
        GeometryReader { layout in
            let size = layout.size
            let mapping = guide.frame.flatMap { PreviewMapping(source: $0.size, viewport: size, mirrored: mirror) }
            ZStack {
                LivePreview(camera: camera, angle: state.rotationAngle, mirrored: mirror, active: state.isRunning)
                #if DEBUG
                if diagnostic {
                    Color.pink.opacity(0.32)
                    Text("VF   •   HUD").font(.headline.monospaced()).padding(8)
                        .background(.yellow, in: Capsule()).foregroundStyle(.black)
                        .position(x: size.width * 0.72, y: size.height * 0.3)
                }
                #endif
                Canvas { canvas, s in
                    if grid {
                        var thirds = Path()
                        for n in [1.0 / 3, 2.0 / 3] {
                            thirds.move(to: .init(x: s.width * n, y: 0))
                            thirds.addLine(to: .init(x: s.width * n, y: s.height))
                            thirds.move(to: .init(x: 0, y: s.height * n))
                            thirds.addLine(to: .init(x: s.width, y: s.height * n))
                        }
                        canvas.stroke(thirds, with: .color(.white.opacity(0.44)), lineWidth: 0.7)
                    }
                    if let mapping, let sample = guide.frame, sample.fresh(at: FrameSample.now) {
                        if guide.zebra {
                            var stripes = Path()
                            for rect in sample.zebra {
                                let cell = mapping.display(rect)
                                stripes.move(to: .init(x: cell.minX, y: cell.maxY))
                                stripes.addLine(to: .init(x: cell.maxX, y: cell.minY))
                            }
                            canvas.stroke(stripes, with: .color(.black.opacity(0.55)), lineWidth: 2)
                        }
                        if guide.tracking, let subject = sample.rect {
                            let box = mapping.display(subject)
                            let center = mapping.display(CGPoint(x: guide.target.x, y: 0.5))
                            let corners = Path(roundedRect: box, cornerRadius: 8)
                            canvas.stroke(corners, with: .color(.black.opacity(0.4)), lineWidth: 4)
                            canvas.stroke(corners, with: .color(.white), lineWidth: 2)
                            if guide.mode == .quick { return }
                            let target = CGRect(x: center.x - 24, y: center.y - 24, width: 48, height: 48)
                            canvas.stroke(Path(ellipseIn: target), with: .color(.mint),
                                          style: StrokeStyle(lineWidth: 2, dash: guide.locked ? [] : [6, 4]))
                            let point = CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)
                            canvas.fill(Path(ellipseIn: point), with: .color(.mint))
                            if guide.pulse {
                                canvas.stroke(Path(ellipseIn: target.insetBy(dx: -7, dy: -7)),
                                              with: .color(.white), lineWidth: 2)
                            }
                        }
                    }
                }
                #if DEBUG
                if guide.viewport == size, let cue = guide.sceneCue(state), pinch == nil {
                    LandscapeHUD(cue: cue, sky: guide.preferSky)
                }
                #endif
                if let roll = guide.roll, guide.level, state.photoDirectionMatchesPreview {
                    ZStack {
                        Capsule().fill(.black.opacity(0.45)).frame(width: 115, height: 4)
                        Capsule().fill(.white).frame(width: 115, height: 1)
                        Capsule().fill(.yellow).frame(width: 58, height: 2).rotationEffect(.degrees(-roll))
                    }.shadow(radius: 2)
                }
                if let pinch, let factor = try? state.pinchTarget(by: pinch.scale, configurationID: pinch.version) {
                    Text("松手应用 " + ZoomSource.label(factor * state.displayZoomFactor / state.zoomFactor))
                        .font(.headline.monospacedDigit()).foregroundStyle(.yellow).padding(12)
                        .background(.black.opacity(0.72), in: Capsule())
                }
                if guide.histogram, let bins = guide.frame?.light.histogram {
                    Canvas { canvas, size in
                        let step = size.width / CGFloat(bins.count)
                        for (index, value) in bins.enumerated() {
                            let height = size.height * value
                            let bar = CGRect(x: CGFloat(index) * step, y: size.height - height, width: step, height: height)
                            canvas.fill(Path(bar), with: .color(.white.opacity(0.86)))
                        }
                    }
                    .frame(width: 100, height: 48).padding(6).background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
                    .accessibilityLabel("预览亮度直方图")
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(MagnifyGesture().updating($pinch) { value, pending, _ in
                guard camera.state.zoomRange != nil else { return }
                pending = Pinch(version: pending?.version ?? camera.state.configurationID,
                                scale: Double(value.magnification))
            }.onEnded { value in
                guard let pinch, camera.state.zoomRange != nil else { return }
                camera.zoom(by: Double(value.magnification), configurationID: pinch.version)
            })
            .onTapGesture { point in
                guard guide.enabled, !guide.locked, guide.frame?.fresh(at: FrameSample.now) == true,
                      let source = mapping?.source(point) else { return }
                select(source)
            }
        }.clipped()
        #if DEBUG
        .onGeometryChange(for: CGSize.self) { $0.size } action: { guide.viewport = $0 }
        #endif
    }
}
