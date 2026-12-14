import SwiftUI

struct ExploreStrip: View {
    @Bindable var guide: GuideController
    let state: CameraState
    @Binding var editing: Bool
    let wide: Bool
    @Environment(\.scenePhase) private var phase
    private var cloud: DeepSeekComparison { guide.deepSeek }

    var body: some View {
        VStack(spacing: 5) {
            if !guide.locked {
                if editing {
                    HStack {
                        TextField("例如，右边多留一些空间", text: $guide.intent)
                            .submitLabel(.done).onSubmit(compare).autocorrectionDisabled()
                            .onChange(of: guide.intent) { _, _ in guide.changeIntent() }
                        Button("比较", action: compare)
                        Button("关闭", systemImage: "xmark") { editing = false }.labelStyle(.iconOnly)
                    }.padding(7)
                } else if cloud.isComparing {
                    Button("取消 DeepSeek 比较") { cloud.cancel() }
                } else if let pick = cloud.suggestion {
                    HStack {
                        Button("采用 DeepSeek · " + pick.rawValue) {
                            cloud.observe(guide, state: state)
                            if cloud.suggestion == pick { guide.select(pick) }
                        }
                        Button("忽略", systemImage: "xmark") { cloud.cancel() }.labelStyle(.iconOnly)
                    }
                } else if let message = cloud.message {
                    Button(message + "  ×") { cloud.cancel() }.lineLimit(2)
                } else {
                    HStack(spacing: 12) {
                        localComparison
                        #if DEBUG
                        if state.mode == .photo && !guide.planner.isPlanning && guide.cards.count > 1 &&
                            guide.frame?.observation?.partial == false {
                            Button("DeepSeek", systemImage: "cloud") {
                                cloud.present(DeepSeekSnapshot.live(guide, state: state))
                            }.accessibilityLabel("查看 DeepSeek 比较内容")
                        }
                        #endif
                    }.lineLimit(1).minimumScaleFactor(0.8)
                }
                if !editing {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(guide.cards) { card in
                                ZStack(alignment: .topTrailing) {
                                    Button {
                                        guide.select(card.id)
                                    } label: {
                                        Image(decorative: card.image, scale: 1).resizable().scaledToFill()
                                            .frame(width: 86, height: wide ? 50 : 78).clipped()
                                            .overlay(alignment: .bottom) {
                                                Text(card.id.rawValue).font(.caption2.bold()).foregroundStyle(.white)
                                                    .padding(3).frame(maxWidth: .infinity).background(.black.opacity(0.5))
                                            }
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 10)
                                                    .strokeBorder(guide.destination == nil && guide.target == card.id ? Color.mint : .white.opacity(0.25), lineWidth: 2)
                                            }
                                    }.accessibilityLabel("选择" + card.id.rawValue)
                                    .simultaneousGesture(LongPressGesture().onEnded { _ in
                                        guide.select(card.id)
                                        if !guide.locked { guide.toggleLock() }
                                    })
                                    Button {
                                        guide.reject(card.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.65))
                                            .frame(width: 32, height: 32)
                                    }.accessibilityLabel("拒绝" + card.id.rawValue)
                                }
                            }
                        }
                    }.frame(maxWidth: 274)
                }
            }
        }.font(.footnote).padding(6).background(.black.opacity(guide.locked ? 0 : 0.62), in: RoundedRectangle(cornerRadius: 16))
        .sheet(isPresented: Binding(get: { cloud.reviewing }, set: { shown in
            if !shown && cloud.reviewing { cloud.cancel() }
        })) {
            DeepSeekApproval(cloud: cloud, planner: guide.planner)
        }
        .onChange(of: phase) { _, phase in if phase != .active { cloud.cancel() } }
        .onChange(of: state.isZooming) { _, zooming in if zooming { cloud.cancel() } }
        .onChange(of: state.configurationID) { _, _ in cloud.cancel() }
    }

    @ViewBuilder private var localComparison: some View {
        if guide.planner.isPlanning {
            Button("取消比较") { guide.planner.cancel() }
        } else if let pick = guide.planner.suggestion, guide.choices.contains(where: { $0.target == pick }) {
            Button("采用建议 · " + pick.rawValue) { guide.select(pick) }
        } else if let message = guide.planner.message {
            Button(message + "  ×") { guide.planner.cancel() }.lineLimit(2)
        } else if guide.planner.isAvailable && guide.choices.count > 1 {
            Button("描述构图意图", systemImage: "text.bubble") { editing = true }
        } else {
            Text(guide.choices.isEmpty ? "暂无可行裁切" : "本机裁切预览 · 不影响原片")
                .foregroundStyle(.secondary)
        }
    }

    private func compare() {
        editing = false
        guide.compare(state)
    }
}

private struct DeepSeekApproval: View {
    let cloud: DeepSeekComparison
    let planner: FramingPlanner
    @State private var preference = DeepSeekPayload.Preference.balance
    @State private var key = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("构图偏好", selection: $preference) {
                        ForEach(DeepSeekPayload.Preference.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    SecureField("本次使用的 API Key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .privacySensitive()
                } footer: {
                    Text("密钥仅用于本次向 api.deepseek.com 鉴权，App 不保存。只发送所选偏好及下列候选编号和百分数。不会上传照片、地点或输入的构图文字。留白相对当前选区计算，局部纹理框可能仅含主体的一部分。")
                }
                Section("待比较的取景") {
                    if let reviewed = cloud.review {
                        ForEach(reviewed.candidates, id: \.id) { c in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(c.id)   主体横向位置 \(c.anchorX)% · 保留面积 \(c.areaKept)%")
                                Text("留白   左 \(c.left)%   右 \(c.right)%   上 \(c.top)%   下 \(c.bottom)%")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }.monospacedDigit()
                        }
                    } else {
                        Text("取景已变化或超过 5 秒，请保持画面稳定并刷新。")
                    }
                    Button("刷新本机候选") { cloud.refresh() }
                }
                Section {
                    if let reviewed = cloud.review {
                        Button("确认并发送一次") {
                            cloud.confirm(reviewed, preference: preference, key: key, planner: planner)
                            if !cloud.reviewing { key = "" }
                        }.disabled(!DeepSeekClient.acceptsKey(key))
                    }
                } footer: {
                    Text("DeepSeek Flash 根据构图比例作建议。调用可能扣费，数据处理和留存以 DeepSeek 服务条款为准。结果需手动采用，取消不能撤回已发送的请求。")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("DeepSeek 构图比较")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { key = ""; cloud.cancel() }
                }
            }
        }
        .onDisappear { key = "" }
    }
}
