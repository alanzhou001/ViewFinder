import SwiftUI

private enum CameraPage: String, Identifiable {
    case permissions, history, editor, report, lab, position
    var id: String { rawValue }
}

private struct FeedKey: Equatable {
    let id: UInt64
    let running, analyzing, enabled, histogram, zebra, level, motion: Bool
    let mode: GuideMode
}

struct CameraView: View {
    @Environment(\.scenePhase) private var phase
    @State private var camera = CameraController()
    @State private var permissions = PermissionModel()
    @State private var guide = GuideController()
    @State private var page: CameraPage?
    @State private var pendingPage: CameraPage?
    @State private var grid = true
    @State private var diagnostic = false
    @State private var intentOpen = false
    @State private var report = ""
    @State private var advice: GuidanceCue?
    @State private var adviceTask = UUID()
    @State private var mutePrompt = false
    @State private var shownMessage: String?

    init() {}

    #if DEBUG
    private var previewFeed: AnyView?
    private var previewParameters: CameraControls.PreviewState?
    init<Feed: View>(previewCamera: CameraController, guide: GuideController, feed: Feed,
                     parameters: CameraControls.PreviewState = .row) {
        previewFeed = AnyView(feed)
        previewParameters = parameters
        _camera = State(initialValue: previewCamera)
        _guide = State(initialValue: guide)
    }
    #endif

    private var landscapeParameters: CameraControls {
        #if DEBUG
        if let previewParameters { return CameraControls(previewCamera: camera, state: previewParameters) }
        #endif
        return CameraControls(camera: camera, floating: true)
    }

    private var state: CameraState { camera.state }
    private var running: Bool { state.isRunning && phase == .active && page == nil && pendingPage == nil }
    private var motionAllowed: Bool { permissions.status(for: .motion) == .authorized }
    private var physicalShutterEnabled: Bool {
        running && state.mode == .photo && state.canCapture && !intentOpen && !guide.deepSeek.reviewing &&
            advice == nil && !mutePrompt && permissions.status(for: .camera) == .authorized
    }
    private var feedKey: FeedKey {
        FeedKey(id: state.configurationID, running: running, analyzing: state.canAnalyze,
                enabled: guide.enabled, histogram: guide.histogram, zebra: guide.zebra, level: guide.level,
                motion: motionAllowed, mode: guide.mode)
    }

    var body: some View {
        #if DEBUG
        if let previewFeed {
            GeometryReader { proxy in
                cameraContent(size: proxy.size, authorized: true, feed: previewFeed)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        } else { captureScreen }
        #else
        captureScreen
        #endif
    }

    private var captureScreen: some View {
        GeometryReader { proxy in
            let correction = state.effectiveLayout
            let size = correction.canvas(in: proxy.size)
            cameraContent(size: size, authorized: permissions.status(for: .camera) == .authorized,
                          feed: ViewfinderFeed(camera: camera, guide: guide, grid: grid, diagnostic: diagnostic) { point in
                              guide.reset(camera, active: running, motionAllowed: motionAllowed, selection: point)
                          })
            .frame(width: size.width, height: size.height)
            .rotationEffect(.degrees(Double(correction.degrees)))
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .modifier(PhotoCaptureButtons(enabled: physicalShutterEnabled) {
            guard physicalShutterEnabled else { return }
            takePhoto()
        })
        .background(Color.black.ignoresSafeArea())
        .tint(.mint)
        .preferredColorScheme(.dark)
        .onAppear { resume() }
        .onChange(of: phase) { _, new in
            switch new {
            case .active: resume()
            case .background:
                permissions.enterBackground()
                guide.reset(camera, active: false, motionAllowed: false)
                camera.stop()
            default: guide.calibration.resetTarget(); guide.revoke(); guide.planner.cancel(); guide.deepSeek.cancel()
            }
        }
        .onChange(of: feedKey, initial: true) { previous, key in
            advice = nil
            intentOpen = false
            let preserve = key.running && previous.running && key.id == previous.id &&
                key.enabled && previous.enabled && previous.analyzing && key.analyzing
            guide.reset(camera, active: key.running, motionAllowed: key.motion, preserve: preserve)
        }
        #if DEBUG
        .onChange(of: guide.calibration.enabled) { _, _ in
            guide.reset(camera, active: running, motionAllowed: motionAllowed, preserve: true)
        }
        .onChange(of: guide.allowRecovery) { _, _ in
            guide.reset(camera, active: running, motionAllowed: motionAllowed)
        }
        .onChange(of: guide.sceneGoal) { _, _ in
            guide.reset(camera, active: running, motionAllowed: motionAllowed)
        }
        #endif
        .onChange(of: guide.viewport) { old, size in
            if state.mode == .photo && size != old {
                guide.updateViewport(state)
            }
        }
        .onChange(of: state.isRecording) { _, _ in guide.planner.cancel(); guide.deepSeek.cancel(); intentOpen = false; advice = nil }
        .onChange(of: state.statusMessage) { _, message in shownMessage = message }
        .task(id: shownMessage) {
            guard shownMessage != nil else { return }
            do { try await Task.sleep(for: .seconds(3)); shownMessage = nil } catch {}
        }
        .fullScreenCover(item: $page, onDismiss: resume) { target in
            switch target {
            case .permissions: PermissionSheet()
            case .history: OriginalsView()
            case .editor: DevelopView()
            case .report: reportView
            case .position:
                #if DEBUG
                PhotoPositionView()
                #else
                EmptyView()
                #endif
            case .lab:
                #if DEBUG
                SpatialLabView()
                #else
                EmptyView()
                #endif
            }
        }
        .confirmationDialog("本次切换为静音录像？", isPresented: $mutePrompt, titleVisibility: .visible) {
            Button("明确使用静音录像") { camera.setMuted(true) }
            Button("取消", role: .cancel) {}
        } message: { Text("视频将没有音轨，直到你重新开启麦克风。") }
        .alert(item: $advice) { cue in
            if guide.canOfferSettings && cue.adjustment != nil && !state.hasParameterLock {
                return Alert(title: Text(cue.title), message: Text(cue.detail + "\n仅在建议仍然有效时应用。"),
                             primaryButton: .default(Text("确认应用")) {
                                guard guide.task == adviceTask else { return }
                                guide.apply(cue, camera: camera)
                             }, secondaryButton: .cancel(Text("取消")))
            }
            return Alert(title: Text(cue.title), message: Text(cue.detail), dismissButton: .default(Text("好")))
        }
    }

    private func cameraContent<Feed: View>(size: CGSize, authorized: Bool, feed: Feed) -> some View {
        let wide = size.width > size.height
        let layout = authorized ? LandscapePhotoLayout(canvas: size, state: state) : nil
        return VStack(spacing: 0) {
            if layout == nil { topBar(wide: wide) }
            if authorized {
                let axis = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                axis {
                    VStack(spacing: 0) {
                        live(wide: wide, layout: layout, feed: feed)
                        if wide && state.isRunning && layout == nil { CameraControls(camera: camera) }
                    }
                    if state.isRunning || state.isRecording {
                        if let layout, layout.compact { compactControls.frame(width: layout.rail) }
                        else { controls(wide: wide) }
                    }
                }
            } else { landing }
            if !state.isRunning && !state.isRecording && !wide {
                Label("仅在本机处理", systemImage: "lock.shield")
                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 22)
            }
        }
    }

    private var landing: some View {
        CameraLanding(status: permissions.status(for: .camera), error: state.errorMessage, locked: state.hasParameterLock,
                      openCamera: {
            if state.hasParameterLock { camera.resetParameters(); camera.start() }
            else { request(.camera) }
        }, openEditor: { open(.editor) })
    }

    private func topBar(wide: Bool, floating: Bool = false) -> some View {
        HStack(spacing: floating ? 5 : 10) {
            if state.isRunning || state.isRecording {
                Button {
                    guide.enabled.toggle()
                    if !guide.enabled { guide.intent = ""; guide.planner.cancel(); guide.deepSeek.cancel() }
                } label: {
                    Text("AI").font(.headline.bold()).foregroundStyle(guide.enabled ? Color.mint : .secondary)
                        .frame(width: 42, height: 32)
                        .background(floating ? Color.black.opacity(0.56) : .white.opacity(0.09), in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel(guide.enabled ? "关闭 AI 辅助" : "开启 AI 辅助")
                Spacer()
                if let date = state.recordingStarted {
                    HStack(spacing: 5) {
                        Circle().fill(.red).frame(width: 8, height: 8)
                        Text(date, style: .timer).font(.headline.monospacedDigit()).fixedSize()
                        Image(systemName: state.isMuted ? "mic.slash.fill" : "mic.fill")
                            .foregroundStyle(state.isMuted ? Color.yellow : .white)
                            .accessibilityLabel(state.isMuted ? "静音录制" : "已接入麦克风")
                    }
                } else {
                    FormatMenu(camera: camera)
                }
                if floating && guide.enabled && state.canAnalyze {
                    Spacer(minLength: 0)
                    landscapeHint
                }
                Spacer()
                Button { grid.toggle() } label: {
                    Image(systemName: "grid").foregroundStyle(grid ? Color.mint : .white)
                        .frame(width: floating ? 44 : 40, height: 44)
                        .background(.black.opacity(floating ? 0.56 : 0), in: Circle())
                }.accessibilityLabel("三分网格")
            } else {
                Label("ViewFinder", systemImage: "viewfinder").font(.title3.bold()).foregroundStyle(.white)
                Spacer()
                Button("拍摄记录", systemImage: "photo.stack") { open(.history) }.labelStyle(.iconOnly)
                    .frame(width: 42, height: 44)
            }
            Menu {
                if state.isRunning {
                    Toggle("直方图", isOn: $guide.histogram)
                    Toggle("高光斑马纹", isOn: $guide.zebra)
                    if motionAllowed { Toggle("水平仪", isOn: $guide.level) }
                    else { Button("设置水平仪权限") { open(.permissions) }.disabled(state.isRecording) }
                    #if DEBUG
                    if state.mode == .photo, state.lens?.isFront == false {
                        Button("三维机位助手 · 独立预览", systemImage: "viewfinder") {
                            guard state.mode == .photo, state.lens?.isFront == false, !state.isBusy,
                                  !state.hasParameterLock, !state.photoInFlight,
                                  permissions.status(for: .camera) == .authorized else { return }
                            open(.position)
                        }.disabled(state.hasParameterLock || state.isBusy || state.photoInFlight || state.lens?.title != "主摄")
                    }
                    #endif
                    Toggle("允许确认后应用参数", isOn: $guide.canOfferSettings)
                    #if DEBUG
                    if state.mode == .photo {
                        Toggle("短暂出画重识别", isOn: $guide.allowRecovery)
                        Toggle("自动标定助手", isOn: Binding(get: { guide.calibration.enabled },
                            set: { guide.calibration.enabled = $0 }))
                            .disabled(!guide.enabled || guide.mode == .quick)
                        Button("标定与跟踪报告", systemImage: "scope") {
                            report = guide.calibration.report + "\n\n" + guide.geometryReport(state) + "\n" + guide.trackingReport
                            open(.report)
                        }
                    }
                    Toggle("原片隔离测试色标", isOn: $diagnostic)
                    #endif
                    Divider()
                    Button("当前设备能力", systemImage: "list.bullet.rectangle") {
                        report = state.capabilityReport + "\n" + guide.geometryReport(state) + "\n\n" + camera.metricsReport + "\n本次进程端侧规划请求 \(guide.planner.requestCount) 次"
                        report += "\n\n" + guide.trackingReport + "\n" + guide.calibration.report
                        open(.report)
                    }.disabled(state.isRecording)
                }
                if !state.isRecording {
                    Button("照片调色", systemImage: "camera.filters") { open(.editor) }
                    Button("拍摄记录", systemImage: "photo.stack") { open(.history) }
                    Button("拍摄权限", systemImage: "lock.shield") { open(.permissions) }
                    #if DEBUG
                    Button("空间实验室", systemImage: "arkit") { open(.lab) }.disabled(state.hasParameterLock)
                    #endif
                }
            } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                    .background(.black.opacity(floating ? 0.56 : 0), in: Circle())
            }.accessibilityLabel("工具与设置")
        }.tint(.white).padding(.horizontal, floating ? 6 : 16).frame(height: 48)
    }

    @ViewBuilder private var landscapeHint: some View {
        #if DEBUG
        if guide.offersScene(state), !guide.hasSubject, !guide.lost {
            if let goal = guide.sceneGoal {
                SceneHint(goal: goal, cue: guide.sceneCue(state), sky: $guide.preferSky)
            } else {
                HStack(spacing: 4) {
                    SceneSelector(goal: $guide.sceneGoal)
                    ViewThatFits(in: .horizontal) {
                        hintBar.fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
            }
        } else { hintBar }
        #else
        hintBar
        #endif
    }

    private func live<Feed: View>(wide: Bool, layout: LandscapePhotoLayout?, feed: Feed) -> some View {
        ZStack {
            if let layout {
                feed.frame(width: layout.preview.width, height: layout.preview.height)
                    .position(x: layout.preview.midX, y: layout.preview.midY)
            } else if state.mode == .photo, let size = state.photoSize, size.width > 0, size.height > 0 {
                let ratio = CGFloat(max(size.width, size.height)) / CGFloat(min(size.width, size.height))
                feed.aspectRatio(wide ? ratio : 1 / ratio, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { feed }
            if !state.isRunning {
                Color.black
                if !state.isRecording { landing }
            } else {
                VStack(spacing: 6) {
                    if layout != nil { topBar(wide: true, floating: true) }
                    if let error = state.errorMessage {
                        notice(error, color: .orange)
                    } else if !state.photoDirectionMatchesPreview {
                        notice("照片按手机方向保存 · 旋转界面后恢复引导", color: .yellow)
                    } else if let shownMessage { notice(shownMessage) }
                    else if let review = guide.review.message, guide.enabled, !state.isRecording { notice(review) }
                    #if DEBUG
                    if !wide, guide.offersScene(state), !guide.hasSubject, !guide.lost, let goal = guide.sceneGoal {
                        SceneHint(goal: goal, cue: guide.sceneCue(state), sky: $guide.preferSky)
                    }
                    #endif
                    if state.mode == .video && !state.isRecording { microphone }
                    Spacer(minLength: 0)
                    if guide.enabled && state.canAnalyze {
                        if state.mode == .photo, guide.calibration.enabled, guide.mode != .quick,
                           guide.calibration.turn == nil, !guide.calibration.aligned {
                            Text(guide.calibration.status)
                                .font(.caption.weight(.medium)).foregroundStyle(.white)
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(.black.opacity(0.60), in: Capsule())
                                .padding(.horizontal, wide ? 74 : 5)
                                .allowsHitTesting(false)
                        }
                        if state.lens?.isFront == true && guide.tracking && !wide {
                            notice("镜像预览 · 左右以原片为准")
                        }
                        if guide.mode == .explore, guide.tracking, !state.isRecording {
                            ExploreStrip(guide: guide, state: state, editing: $intentOpen, wide: wide)
                                .padding(.horizontal, layout == nil ? 0 : 64)
                        }
                        if layout == nil {
                            #if DEBUG
                            if guide.hasSubject || guide.lost {
                                hintBar
                            } else if guide.offersScene(state) && (!wide || guide.sceneGoal == nil) {
                                HStack(spacing: 5) {
                                    SceneSelector(goal: $guide.sceneGoal)
                                    if guide.sceneGoal == nil { hintBar }
                                }
                            } else if !guide.offersScene(state) { hintBar }
                            #else
                            hintBar
                            #endif
                        }
                    }
                    if !wide { zoomStrip(wide: false) }
                    if layout != nil {
                        landscapeParameters
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                    }
                }
                .padding(layout == nil ? 8 : 0)
                .padding(.vertical, layout == nil ? 0 : 5)
                if let layout {
                    sideStrip(layout, width: 56, alignment: .leading) { compact in
                        zoomStrip(wide: true, compact: compact)
                    }
                    #if DEBUG
                    if guide.offersScene(state), !guide.hasSubject, !guide.lost, guide.sceneGoal != nil {
                        sideStrip(layout, width: 68, alignment: .trailing) { compact in
                            SceneSelector(goal: $guide.sceneGoal, vertical: true, compact: compact)
                        }
                    }
                    #endif
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private func sideStrip<Content: View>(_ layout: LandscapePhotoLayout, width: CGFloat, alignment: Alignment,
                                          @ViewBuilder content: (Bool) -> Content) -> some View {
        let range = layout.sideRange
        let height = range.upperBound - range.lowerBound
        return ViewThatFits(in: .vertical) {
            content(false).fixedSize()
            content(true)
        }
        .frame(width: width, height: height)
        .frame(maxWidth: .infinity, alignment: alignment)
        .padding(.horizontal, 5)
        .offset(y: range.lowerBound + height / 2 - layout.stage.height / 2)
    }

    @ViewBuilder private func zoomStrip(wide: Bool, compact: Bool = false) -> some View {
        if state.mode == .photo, !state.zoomOptions.isEmpty, !state.hardwareZoom.isFullscreen {
            PhotoZoomStrip(camera: camera, wide: wide, compact: compact)
        }
    }

    private func notice(_ text: String, color: Color = .white) -> some View {
        Text(text).font(.footnote.weight(.medium)).foregroundStyle(color).multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 7).background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 13))
    }

    private var microphone: some View {
        HStack {
            if state.isMuted {
                Button("静音 · 恢复收音", systemImage: "mic.slash.fill") {
                    if permissions.status(for: .microphone) == .authorized { camera.setMuted(false) }
                    else { request(.microphone, restoreAudio: true) }
                }.tint(.yellow)
            } else {
                if !state.hasAudioInput {
                    Button("启用麦克风", systemImage: "mic") { request(.microphone) }
                }
                Button(state.hasAudioInput ? "有声" : "静音录像", systemImage: state.hasAudioInput ? "mic.fill" : "mic.slash") {
                    mutePrompt = true
                }
            }
        }.font(.subheadline).padding(9).background(.black.opacity(0.68), in: Capsule())
    }

    @ViewBuilder private var hintBar: some View {
        HStack(spacing: 8) {
            if guide.tracking && guide.mode != .quick {
                Menu {
                    ForEach(FramingTarget.allCases) { target in
                        Button(target.rawValue) { guide.select(target) }
                    }
                    if state.mode == .photo {
                        Divider()
                        Button("左上交点") { guide.setDestination(.init(x: 1.0/3, y: 1.0/3)) }
                        Button("右上交点") { guide.setDestination(.init(x: 2.0/3, y: 1.0/3)) }
                        Button("左下交点") { guide.setDestination(.init(x: 1.0/3, y: 2.0/3)) }
                        Button("右下交点") { guide.setDestination(.init(x: 2.0/3, y: 2.0/3)) }
                        Divider()
                        Button("补选主体细节") { guide.correction = .include }
                        Button("排除多选区域") { guide.correction = .exclude }
                    }
                } label: {
                    Label(guide.targetName, systemImage: "scope")
                }.disabled(guide.locked)
                if let correction = guide.correction {
                    Button(correction == .include ? "点选补充处 · 取消" : "点选排除处 · 取消") { guide.correction = nil }
                } else if state.mode == .photo && !guide.locked {
                    Text(guide.frame?.observation?.partial == true ? "部分出画" :
                         guide.frame?.observation?.usesLocalFeatures == true ? "局部特征" : "长按移落点")
                        .foregroundStyle(.cyan).lineLimit(1)
                }
                Button(guide.locked ? "解锁" : "固定", systemImage: guide.locked ? "lock.fill" : "lock.open") {
                    guide.toggleLock()
                }.labelStyle(.iconOnly)
                Button("清除主体", systemImage: "xmark.circle") {
                    guide.reset(camera, active: running, motionAllowed: motionAllowed)
                }.labelStyle(.iconOnly)
            } else if guide.tracking {
                Button("清除主体", systemImage: "xmark.circle") {
                    guide.reset(camera, active: running, motionAllowed: motionAllowed)
                }
            } else if !state.isRecording {
                if guide.selecting {
                    Text(guide.frame?.observation?.recovering == true ? "正在重新确认主体" : "正在识别主体")
                } else if guide.lost {
                    Button(state.mode == .photo ? "未能确认 · 重选或长按框选" : "跟踪中断 · 重置") {
                        guide.reset(camera, active: running, motionAllowed: motionAllowed)
                    }
                } else { Text(state.mode == .photo ? "点选或长按框选" : "轻点主体") }
            }
            if let cue = guide.advice, !state.isRecording && (!guide.tracking || guide.mode == .quick) {
                Divider().frame(height: 15)
                Button { adviceTask = guide.task; advice = cue } label: {
                    Text(cue.title).lineLimit(1)
                }
            }
        }.font(.footnote.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 36)
            .background(.black.opacity(0.62), in: Capsule())
    }

    private var compactControls: some View {
        VStack(spacing: 3) {
            Menu {
                ForEach(GuideMode.allCases) { mode in
                    Button(mode.rawValue) { guide.mode = mode }
                }
            } label: {
                Label(guide.mode.rawValue, systemImage: "chevron.down")
                    .font(.subheadline.bold()).frame(minWidth: 76, minHeight: 44)
            }.disabled(!guide.enabled)
            gallery
            Spacer(minLength: 0)
            shutter
            Spacer(minLength: 0)
            lens
            Menu {
                ForEach(CameraMode.allCases) { mode in
                    Button(mode.title) { if mode != state.mode { camera.setMode(mode) } }
                }
            } label: {
                Label(state.mode.title, systemImage: "chevron.down")
                    .font(.subheadline.bold()).frame(minWidth: 76, minHeight: 44)
            }.tint(.yellow).disabled(state.isBusy)
        }
    }

    @ViewBuilder private func controls(wide: Bool) -> some View {
        if wide {
            VStack(spacing: 3) {
                modes
                    .frame(height: state.mode == .photo ? 90 : nil, alignment: .top)
                Spacer(minLength: 0)
                shutter
                Spacer(minLength: 0)
                HStack { gallery; lens }
                cameraModes
            }.frame(width: LandscapePhotoLayout.regularRail)
        } else {
            VStack(spacing: 3) {
                CameraControls(camera: camera)
                modes
                HStack {
                    gallery.frame(width: 80)
                    Spacer()
                    shutter
                    Spacer()
                    lens.frame(width: 80)
                }.padding(.horizontal, 26)
                cameraModes
            }.padding(.vertical, 4)
        }
    }

    private var modes: some View {
        HStack(spacing: 2) {
            ForEach(GuideMode.allCases) { mode in
                Button {
                    guide.mode = mode
                } label: {
                    Text(mode.rawValue).font(.subheadline.weight(.semibold))
                        .foregroundStyle(guide.mode == mode ? .black : .white)
                        .padding(.horizontal, 9).frame(height: 33)
                        .background(guide.mode == mode ? Color.mint : .clear, in: Capsule())
                }
            }
        }
        .disabled(!guide.enabled || state.isRecording)
        .opacity(guide.enabled && !state.isRecording ? 1 : 0.4)
    }

    private var cameraModes: some View {
        HStack(spacing: 16) {
            ForEach(CameraMode.allCases) { mode in
                Button(mode.title) { if mode != state.mode { camera.setMode(mode) } }
                    .font(.subheadline.bold()).frame(minWidth: 44, minHeight: 39)
                    .foregroundStyle(state.mode == mode ? Color.yellow : .white)
                    .disabled(state.isRecording || state.isBusy)
            }
        }
    }

    private func takePhoto() {
        guard running, state.mode == .photo, state.canCapture else { return }
        guide.revoke()
        let probe = guide.enabled && guide.mode != .quick ?
            guide.calibration.prepare(guide.frame, state: state, viewport: guide.viewport) : nil
        camera.shutter(intent: CaptureIntent(task: guide.task, mode: guide.mode,
                                             target: guide.tracking && guide.destination == nil ? guide.target : nil,
                                             enabled: guide.enabled, locked: guide.locked), calibration: probe)
        guide.planner.cancel(); guide.deepSeek.cancel()
        intentOpen = false
    }

    private var shutter: some View {
        Button {
            if state.isRecording { camera.stopRecording(); return }
            guard state.canCapture else { return }
            if state.mode == .photo { takePhoto(); return }
            guide.revoke()
            camera.startRecording()
            guide.planner.cancel(); guide.deepSeek.cancel()
            intentOpen = false
        } label: {
            ZStack {
                if guide.enabled && guide.pulse && !state.isRecording {
                    Circle().strokeBorder(.mint, lineWidth: 3).frame(width: 78, height: 78).scaleEffect(1.13)
                }
                Circle().strokeBorder(.white, lineWidth: 3).frame(width: 78, height: 78)
                RoundedRectangle(cornerRadius: state.isRecording ? 6 : 36)
                    .fill(state.mode == .photo ? .white : .red)
                    .frame(width: state.isRecording ? 32 : 66, height: state.isRecording ? 32 : 66)
            }
        }
        .accessibilityLabel(state.isRecording ? "停止录制" : state.mode == .photo ? "拍照" : "开始录制")
        .disabled(!state.isRecording && !state.canCapture)
        .opacity(state.isRecording || state.canCapture ? 1 : 0.42)
    }

    private var gallery: some View {
        Button { open(.history) } label: {
            if let image = guide.review.latest, guide.enabled {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .frame(width: 47, height: 47).clipShape(RoundedRectangle(cornerRadius: 13))
            } else {
                Image(systemName: "photo.stack").font(.title3).frame(width: 48, height: 48)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
            }
        }.accessibilityLabel("拍摄记录").disabled(state.isRecording).tint(.white)
    }

    private var lens: some View {
        Menu {
            ForEach(state.lenses) { device in
                Button {
                    if device != state.lens { camera.selectLens(device) }
                } label: {
                    if device == state.lens { Label(device.title, systemImage: "checkmark") }
                    else { Text(device.title) }
                }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: "camera.rotate").font(.title3)
                Text(state.lens?.title ?? "镜头").font(.caption2).lineLimit(1).minimumScaleFactor(0.65)
            }.frame(width: 73, height: 48)
        }.tint(.yellow).disabled(state.isRecording || state.isBusy)
    }

    private var reportView: some View {
        NavigationStack {
            ScrollView {
                Text(report).font(.footnote.monospacedDigit()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle("设备能力快照").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { page = nil } }
                ToolbarItem(placement: .primaryAction) { ShareLink(item: report) }
            }
        }
    }

    private func open(_ destination: CameraPage) {
        guard !state.isRecording, page == nil, pendingPage == nil else { return }
        guide.revoke()
        guide.deepSeek.cancel()
        guide.calibration.invalidate()
        pendingPage = destination
        camera.stopForHandoff {
            page = destination
            pendingPage = nil
        }
    }

    private func resume() {
        permissions.enterForeground()
        guard phase == .active, page == nil, pendingPage == nil else { return }
        if permissions.status(for: .camera) == .authorized { camera.start() }
        else if state.isRunning { camera.stop() }
    }

    private func request(_ kind: PermissionKind, restoreAudio: Bool = false) {
        switch permissions.status(for: kind) {
        case .authorized: resume()
        case .notDetermined:
            let task = permissions.request(kind)
            Task {
                await task?.value
                guard phase != .background else { return }
                resume()
                if restoreAudio && permissions.status(for: .microphone) == .authorized { camera.setMuted(false) }
            }
        default: open(.permissions)
        }
    }
}
