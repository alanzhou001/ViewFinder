#if DEBUG
import SwiftUI

private final class ReplayControls: ObservableObject {
    @Published var run = SyntheticRun()
}

struct SyntheticRunView: View {
    @StateObject private var controls = ReplayControls()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let run = controls.run
        let shot = run.current
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("纯合成 · 不启用相机或麦克风，不生成录像。")
                    .foregroundStyle(.secondary)
                Picker("路线", selection: Binding(
                    get: { shot.path }, set: { controls.run = SyntheticRun(path: $0) }
                )) {
                    ForEach(SyntheticFrame.Path.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(run.phase != .rehearsal)
                SyntheticScene(shot: shot, selectable: run.phase != .stopped) { controls.run.apply(.select) }
                    .aspectRatio(1.5, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                HStack {
                    Text("过门 \(shot.gates.count) / 3").bold()
                    Spacer()
                    Text(String(format: "第 %d 帧 · %.2f s", shot.frame, shot.elapsed)).monospacedDigit()
                }
                if run.phase == .stopped {
                    Slider(value: Binding(
                        get: { Double(shot.frame) },
                        set: { controls.run.seek(to: Int($0)) }
                    ), in: 0...Double(max(run.length, 1)), step: 1)
                    .disabled(run.length == 0).accessibilityLabel("逐帧回看")
                    Text("已停止 · 拖动时间轴回看。重新排练会清空本次记录。")
                } else {
                    ProgressView(value: Double(min(shot.frame, SyntheticFrame.end)), total: Double(SyntheticFrame.end))
                    Text(shot.arrived ? "到达终点，回放仍在继续。请手动停止。" : "8 秒节拍 · 停步时节拍继续，门序保持。")
                }
                Text(shot.covered ? "主体被遮挡" : shot.gates.canShowSubject
                     ? "已选人物 · 黄色标线是右三分线" : shot.subjectX == nil ? "人物已出画" : "点选画中人物，观察右三分线构图。")
                if !shot.versionMatches {
                    Text("空间版本已变，旧路线失效。停止后可重新排练。")
                } else if shot.gates.needsReview {
                    Text("姿态丢失，保留可信二维主体。恢复后不会补算过门。")
                }
                if run.phase == .playing {
                    HStack {
                        Button(shot.paused ? "继续移动" : "停步") { controls.run.apply(.step) }.disabled(shot.arrived)
                        Button(shot.covered ? "解除遮挡" : "遮挡主体") { controls.run.apply(.cover) }
                    }
                    HStack {
                        Button(shot.gates.needsReview ? "复核并恢复姿态" : "丢失姿态") { controls.run.apply(.pose) }
                        Button("重置空间") { controls.run.apply(.resetWorld) }
                    }.disabled(!shot.versionMatches)
                }
                if !run.events.isEmpty {
                    Divider()
                    Text("本次合成事件 · 24 fps").bold()
                    Text(run.events.reversed().map { "第 \($0.frame.frame) 帧  \($0.label)" }.joined(separator: "\n"))
                        .monospacedDigit().textSelection(.enabled)
                }
            }.font(.subheadline).buttonStyle(.bordered).padding()
        }
        .navigationTitle("合成三门回放")
        .safeAreaInset(edge: .bottom) {
            Group {
                switch run.phase {
                case .rehearsal:
                    Button("开始合成回放") { controls.run.start() }
                case .playing:
                    Button("停止回放") { controls.run.stop() }.tint(.red)
                case .stopped:
                    Button("重新排练") { controls.run = SyntheticRun(path: shot.path) }
                }
            }.buttonStyle(.borderedProminent).padding()
        }
        .task(id: run.phase == .playing) {
            guard controls.run.phase == .playing else { return }
            while !Task.isCancelled && controls.run.phase == .playing {
                do { try await Task.sleep(for: .seconds(1.0 / Double(SyntheticFrame.fps))) }
                catch { return }
                controls.run.tick()
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { controls.run.stop() } }
        .onDisappear { controls.run.stop() }
    }
}

private struct SyntheticScene: View {
    let shot: SyntheticFrame
    let selectable: Bool
    let select: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Color(red: 0.04, green: 0.09, blue: 0.15)
                Canvas { context, size in
                    let floor = CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)
                    context.fill(Path(floor), with: .color(.white.opacity(0.07)))
                    func xy(_ p: ReplayProjection.XY) -> CGPoint {
                        CGPoint(x: p.x * size.width, y: p.y * size.height)
                    }
                    func path(_ points: [ReplayProjection.XY], closed: Bool = false) -> Path {
                        var line = Path()
                        line.addLines(points.map(xy))
                        if closed { line.closeSubpath() }
                        return line
                    }
                    if shot.gates.canShowSubject {
                        let target = path([[2.0 / 3, 0], [2.0 / 3, 1]])
                        context.stroke(target, with: .color(.yellow), style: .init(lineWidth: 1, dash: [5, 5]))
                    }
                    guard let layout = shot.projection else { return }
                    let floorPath = path(layout.floorPath.compactMap { $0 })
                    context.stroke(floorPath, with: .color(.cyan), style: .init(lineWidth: 2, dash: [4, 4]))
                    context.stroke(path(layout.chevron), with: .color(.cyan), lineWidth: 3)
                    for gate in layout.gates {
                        let tint = Color.cyan.opacity(gate.isCurrent ? 1 : 0.36)
                        context.stroke(path(gate.corners, closed: true), with: .color(tint), lineWidth: gate.isCurrent ? 3 : 1)
                        let top = xy((gate.corners[0] + gate.corners[1]) / 2)
                        context.draw(Text("\(gate.number)").bold().foregroundColor(tint), at: top, anchor: .bottom)
                    }
                    if let marker = layout.edge {
                        let point = xy((marker - 0.5) * 0.88 + 0.5)
                        context.draw(Text("◆ \(shot.gates.count + 1)").bold().foregroundColor(.cyan), at: point)
                    }
                    if let beat = layout.beat {
                        let p = xy(beat)
                        context.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)),
                                     with: .color(.white))
                    }
                }
                if let x = shot.subjectX {
                    Button(action: select) {
                        Image(systemName: "person.fill").font(.system(size: 38))
                            .foregroundStyle(shot.gates.canShowSubject ? .yellow : .white)
                            .frame(width: 48, height: 60).contentShape(Rectangle())
                            .overlay {
                                if shot.gates.canShowSubject { RoundedRectangle(cornerRadius: 6).stroke(.yellow, lineWidth: 2) }
                            }
                    }
                    .accessibilityLabel(shot.gates.canShowSubject ? "取消选择人物" : "选择人物")
                    .buttonStyle(.plain).allowsHitTesting(selectable)
                    .position(x: size.width * x, y: size.height / 2)
                }
            }
        }
    }
}
#endif
