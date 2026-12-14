import AVFoundation
import SwiftUI

struct CameraControls: View {
    let camera: CameraController
    @State private var selected: Parameter?
    @State private var draft = 0.0
    @State private var version: UInt64 = 0

    private enum Parameter: String, CaseIterable {
        case bias = "EV", iso = "ISO", shutter = "快门", aperture = "光圈", temperature = "白平衡", focus = "焦点"

        func value(_ state: CameraState) -> Double {
            switch self {
            case .bias: state.ev
            case .iso: state.iso
            case .shutter: state.shutter
            case .aperture: state.aperture
            case .temperature: state.whiteBalanceTemperature
            case .focus: state.focusPosition
            }
        }

        func limits(_ state: CameraState) -> ClosedRange<Double>? {
            guard state.isRunning, !state.isBusy else { return nil }
            let range: ClosedRange<Double>?
            switch self {
            case .bias: range = state.exposureLocked ? nil : state.evRange
            case .iso: range = state.supportsManualExposure ? state.isoRange : nil
            case .shutter: range = state.supportsManualExposure ? state.shutterRange : nil
            case .aperture: range = state.supportsManualExposure ? state.apertureRange : nil
            case .temperature: range = state.supportsWhiteBalance ? 2500...10000 : nil
            case .focus: range = state.supportsFocus ? 0...1 : nil
            }
            guard let range, range.lowerBound.isFinite, range.upperBound.isFinite,
                  range.upperBound > range.lowerBound else { return nil }
            return range
        }

        func locked(_ state: CameraState) -> Bool {
            switch self {
            case .bias: false
            case .iso, .shutter, .aperture: state.exposureLocked
            case .temperature: state.whiteBalanceLocked
            case .focus: state.focusLocked
            }
        }

        func label(_ value: Double) -> String {
            guard value.isFinite else { return "—" }
            switch self {
            case .bias: return String(format: "%+.1f", value)
            case .iso: return value > 0 ? String(format: "%.0f", value) : "—"
            case .shutter:
                guard value > 0 else { return "—" }
                return value < 0.5 ? String(format: "1/%.0f", 1 / value) : String(format: "%.2fs", value)
            case .aperture: return value > 0 ? String(format: "ƒ/%.1f", value) : "—"
            case .temperature: return value > 0 ? String(format: "%.0fK", value) : "—"
            case .focus: return String(format: "%.2f", value)
            }
        }
    }

    var body: some View {
        let state = camera.state
        VStack(spacing: 0) {
            if let selected, let bounds = selected.limits(state), version == state.configurationID {
                HStack(spacing: 6) {
                    Button { self.selected = nil } label: {
                        Image(systemName: "xmark").frame(width: 38, height: 44)
                    }
                    .accessibilityLabel("取消更改")
                    Text(selected.label(draft))
                        .font(.caption.monospacedDigit()).foregroundStyle(.mint).frame(minWidth: 56)
                    slider(for: selected, bounds: bounds)
                    Button { apply(selected, state: state) } label: {
                        Image(systemName: "checkmark.circle.fill").font(.title3)
                            .foregroundStyle(.mint).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("应用" + selected.rawValue)
                }
                .frame(height: 44)
                .padding(.horizontal, 6)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Parameter.allCases, id: \.self) { item in
                        let range = item.limits(state)
                        Button {
                            guard let range else { return }
                            let value = item.value(state)
                            draft = value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : range.lowerBound
                            version = state.configurationID
                            selected = selected == item ? nil : item
                        } label: {
                            VStack(spacing: 2) {
                                HStack(spacing: 3) {
                                    Text(item.rawValue)
                                    if item.locked(state) { Image(systemName: "lock.fill") }
                                }.font(.caption2)
                                Text(item.label(item.value(state))).font(.caption.monospacedDigit().weight(.semibold))
                            }
                            .foregroundStyle(selected == item || item.locked(state) ? Color.mint : Color.white)
                            .padding(.horizontal, 7).frame(minWidth: 48, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .disabled(range == nil).opacity(range == nil ? 0.55 : 1)
                    }
                    Button {
                        selected = nil
                        camera.resetParameters()
                    } label: {
                        Label("自动", systemImage: "lock.open")
                            .font(.caption).padding(.horizontal, 8).frame(height: 44)
                    }
                    .accessibilityLabel("解除参数锁并复位曝光补偿")
                    .disabled(!state.isRunning || state.isBusy || (!state.hasParameterLock && state.ev == 0))
                }
            }
            .frame(height: 44)
        }
        .foregroundStyle(.white)
        .tint(.mint)
        .buttonStyle(.plain)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
        .onChange(of: state.configurationID) { _, _ in selected = nil }
    }

    private func slider(for item: Parameter, bounds: ClosedRange<Double>) -> some View {
        let logarithmic = (item == .iso || item == .shutter) && bounds.lowerBound > 0
        let range = logarithmic ? log2(bounds.lowerBound)...log2(bounds.upperBound) : bounds
        let binding = Binding(
            get: { logarithmic ? log2(max(draft, bounds.lowerBound)) : draft },
            set: { draft = min(bounds.upperBound, max(bounds.lowerBound, logarithmic ? exp2($0) : $0)) }
        )
        return Slider(value: binding, in: range)
            .accessibilityLabel(item.rawValue)
            .accessibilityValue(item.label(draft))
    }

    private func apply(_ item: Parameter, state: CameraState) {
        defer { selected = nil }
        guard state.configurationID == version, item.limits(state)?.contains(draft) == true else { return }
        switch item {
        case .bias: camera.setExposureBias(draft)
        case .iso: camera.setExposure(iso: draft, shutter: state.shutter)
        case .shutter: camera.setExposure(iso: state.iso, shutter: draft)
        case .aperture: camera.setAperture(draft)
        case .focus: camera.setFocus(draft)
        case .temperature: camera.setWhiteBalance(draft)
        }
    }
}

struct FormatMenu: View {
    let camera: CameraController

    var body: some View {
        let state = camera.state
        let locked = state.hasParameterLock && state.mode == .video
        Menu {
            if locked { Text("请先解除参数锁再切换视频规格") }
            if state.mode == .photo {
                Section("照片格式") {
                    ForEach(state.photoFormats) { format in
                        choice(format.title + (format.hasRAW ? " · 实验" : ""), selected: state.photoFormat == format) {
                            camera.selectPhotoFormat(format)
                        }
                    }
                }
                Section("尺寸上限") {
                    ForEach(state.photoSizes) { size in
                        choice(size.title + " · " + size.id, selected: state.photoSize == size) {
                            camera.selectPhotoSize(size)
                        }
                    }
                }
            } else {
                Section("视频规格 · 以设备应用结果为准") {
                    ForEach(MovieColor.allCases) { color in
                        let profiles = state.movieProfiles.filter { $0.color == color }
                        if !profiles.isEmpty {
                            Menu(color.title + (color == .standard ? "" : " · 实验")) {
                                profileChoices(profiles, state: state)
                            }
                        }
                    }
                }.disabled(locked)
                Section("当前规格可选编码") {
                    ForEach(state.movieCodecs) { codec in
                        let standard = codec.type == .hevc || codec.type == .h264
                        choice(codec.title + (standard ? "" : " · 实验"), selected: state.movieCodec == codec) {
                            camera.selectMovieCodec(codec)
                        }
                    }
                }.disabled(locked)
            }
        } label: {
            Text(shortLabel(state)).font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.white)
                .padding(.horizontal, 10).frame(height: 30)
                .background(.black.opacity(0.76), in: Capsule()).frame(minHeight: 44)
        }
        .tint(.white)
        .accessibilityLabel("拍摄格式，" + shortLabel(state))
        .disabled(!state.isRunning || state.isBusy || state.isRecording)
    }

    private func shortLabel(_ state: CameraState) -> String {
        if state.mode == .photo { return state.photoFormat.title }
        guard let profile = state.movieProfile else { return "视频规格" }
        let rate = profile.fractional ? String(format: "%.2f", profile.frameRate) : String(profile.fps)
        return "\(profile.height)p · \(rate)"
    }

    private func profileChoices(_ profiles: [MovieProfile], state: CameraState) -> some View {
        let groups = Dictionary(grouping: profiles) { "\($0.width)×\($0.height)" }
        return ForEach(groups.keys.sorted(), id: \.self) { size in
            Menu(size) {
                ForEach(groups[size] ?? []) { profile in
                    choice(profile.title + (profile.isBaseline ? "" : " · 实验"), selected: state.movieProfile == profile) {
                        camera.selectMovieProfile(profile)
                    }
                }
            }
        }
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}
