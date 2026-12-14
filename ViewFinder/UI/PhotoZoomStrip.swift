import SwiftUI

struct PhotoZoomStrip: View {
    let camera: CameraController
    let wide: Bool
    var compact = false

    @ViewBuilder
    var body: some View {
        let state = camera.state
        let options = state.zoomOptions
        if compact {
            Menu {
                ForEach(options) { option in
                    Button {
                        if !option.isSelected { camera.selectZoom(option) }
                    } label: {
                        Text(option.title + " " + option.detail)
                        if let reason = option.reason { Text(reason) }
                    }.disabled(!option.isEnabled)
                }
            } label: {
                VStack(spacing: 2) {
                    Text(ZoomSource.label(state.displayZoomFactor))
                    Text(options.first(where: \.isSelected)?.subtitle ?? (state.lens?.title ?? "") + "裁切")
                        .font(.system(size: 10))
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.footnote.bold()).lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: 54, height: 58)
                .background(.black.opacity(0.65), in: Capsule())
            }.tint(.yellow)
        } else {
            buttons(state, options: options)
        }
    }

    private func buttons(_ state: CameraState, options: [ZoomOption]) -> some View {
        let layout = wide ? AnyLayout(VStackLayout(spacing: 1)) : AnyLayout(HStackLayout(spacing: 2))
        return layout {
            if !options.contains(where: \.isSelected) {
                VStack(spacing: 0) {
                    Text(ZoomSource.label(state.displayZoomFactor))
                    Text((state.lens?.title ?? "") + "裁切").font(.caption2)
                }.foregroundStyle(.yellow).frame(width: 48)
            }
            ForEach(options) { option in
                Button {
                    if !option.isSelected { camera.selectZoom(option) }
                } label: {
                    VStack(spacing: 0) {
                        Text(option.title).font(.footnote.monospacedDigit().bold())
                        Text(option.subtitle)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .frame(width: 47, height: wide ? 32 : 40)
                    .foregroundStyle(option.isSelected ? Color.black : .white)
                    .background(option.isSelected ? Color.yellow : .clear, in: Capsule())
                }
                .disabled(!option.isEnabled)
                .opacity(option.isEnabled || option.isSelected ? 1 : 0.45)
                .accessibilityLabel(option.title + " " + option.detail)
                .accessibilityHint(option.reason ?? "")
                .accessibilityAddTraits(option.isSelected ? .isSelected : [])
                .contextMenu {
                    Text(option.detail)
                    if let reason = option.reason { Text(reason) }
                }
            }
        }
        .font(.footnote.bold()).lineLimit(1).minimumScaleFactor(0.6)
        .padding(3).background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 24))
    }
}
