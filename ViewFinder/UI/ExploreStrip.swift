import SwiftUI

struct ExploreStrip: View {
    @Bindable var guide: GuideController
    let state: CameraState
    @Binding var editing: Bool
    let wide: Bool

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
                } else if guide.planner.isPlanning {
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
    }

    private func compare() {
        editing = false
        guide.compare(state)
    }
}
