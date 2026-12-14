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
    let select: (SubjectSelection) -> Void
    @State private var draft: SubjectDrag?

    private struct SubjectDrag {
        let task: UUID
        let configuration: UInt64
        let origin: CGPoint
        var cursor: CGPoint
        let movingAim: Bool
        var region: CGRect {
            CGRect(x: origin.x, y: origin.y, width: cursor.x - origin.x, height: cursor.y - origin.y).standardized
        }
    }

    private func hold(_ phase: UIGestureRecognizer.State, _ point: CGPoint) {
        let state = camera.state
        guard guide.enabled, !guide.locked, !state.isZooming, state.canAnalyze, state.mode == .photo,
              let frame = guide.frame, frame.fresh(at: FrameSample.now),
              let map = frame.mapping(viewport: guide.viewport, mirrored: state.lens?.isFront == true),
              let current = map.source(point) else { draft = nil; return }
        switch phase {
        case .began:
            draft = SubjectDrag(task: guide.task, configuration: state.configurationID, origin: point,
                                cursor: point, movingAim: guide.tracking && guide.mode != .quick)
        case .changed, .ended:
            guard var active = draft, active.task == guide.task, active.configuration == state.configurationID else {
                draft = nil
                return
            }
            active.cursor = point
            draft = phase == .ended ? nil : active
            if active.movingAim {
                guide.setDestination(map.composition(current))
            } else if phase == .ended, min(active.region.width, active.region.height) >= 18,
                      let start = map.source(active.origin) {
                select(.region(CGRect(x: start.x, y: start.y,
                                      width: current.x - start.x, height: current.y - start.y).standardized))
            }
        default: draft = nil
        }
    }

    var body: some View {
        let state = camera.state
        let mirror = state.lens?.isFront == true
        GeometryReader { layout in
            let size = layout.size
            let mapping = guide.frame?.mapping(viewport: size, mirrored: mirror)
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
                        if state.mode == .video, guide.tracking, let subject = sample.rect {
                            let box = mapping.display(subject)
                            let center = mapping.displayTarget(guide.aim)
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
                if guide.viewport == size, let cue = guide.sceneCue(state), !state.isZooming {
                    LandscapeHUD(cue: cue, sky: guide.preferSky, edgesOnly: guide.hasSubject,
                                 occlusion: guide.frame?.rect.flatMap { mapping?.display($0) })
                        .opacity(guide.hasSubject ? 0.53 : 1)
                }
                #endif
                if guide.viewport == size, state.mode == .photo, guide.tracking, !state.isZooming,
                   let frame = guide.frame, frame.fresh(at: FrameSample.now),
                   let mapping, let observation = frame.observation {
                    SubjectHUD(mapping: mapping, observation: observation,
                               aim: guide.mode == .quick ? nil : guide.aim, locked: guide.locked)
                    #if DEBUG
                    if guide.mode != .quick, !observation.partial, !observation.recovering,
                       guide.calibration.accepts(state, frame: frame, viewport: size) {
                        PhotoTurnHUD(turn: guide.calibration.turn, aligned: guide.calibration.aligned,
                                     target: mapping.displayTarget(guide.aim))
                    }
                    #endif
                }
                if let draft, draft.task == guide.task, draft.configuration == state.configurationID,
                   !draft.movingAim, !state.isZooming {
                    Path(draft.region).stroke(.white, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        .shadow(radius: 2).allowsHitTesting(false)
                }
                if let roll = guide.roll, guide.level, state.photoDirectionMatchesPreview {
                    ZStack {
                        Capsule().fill(.black.opacity(0.45)).frame(width: 115, height: 4)
                        Capsule().fill(.white).frame(width: 115, height: 1)
                        Capsule().fill(.yellow).frame(width: 58, height: 2).rotationEffect(.degrees(-roll))
                    }.shadow(radius: 2)
                }
                if state.isZooming && !state.hardwareZoom.isFullscreen {
                    Text(ZoomSource.label(state.displayZoomFactor))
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
                    .padding(.top, state.mode == .photo && size.width > size.height ? 48 : 0)
                    .padding(.leading, state.mode == .photo && size.width > size.height ? 50 : 0)
                    .allowsHitTesting(false)
                    .accessibilityLabel("预览亮度直方图")
                }
                PhotoGestures(camera: camera, onTap: { point in
                    guard guide.enabled, !guide.locked, !camera.state.isZooming,
                          camera.state.canAnalyze, guide.frame?.fresh(at: FrameSample.now) == true,
                          guide.viewport == size,
                          let source = guide.frame?.mapping(viewport: size, mirrored: mirror)?.source(point) else { return }
                    select(guide.selection(for: source))
                }, onHold: state.mode == .photo && guide.enabled && !guide.locked ? hold : nil)
            }
        }.clipped()
        .sensoryFeedback(.success, trigger: guide.calibration.feedback)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { guide.viewport = $0 }
        .onChange(of: guide.task) { _, _ in draft = nil }
        .onChange(of: guide.viewport) { _, _ in draft = nil }
    }
}
