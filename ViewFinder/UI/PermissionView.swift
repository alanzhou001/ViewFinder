import SwiftUI

struct PermissionView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var model = PermissionModel()
    @State private var settingsFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Label("ViewFinder", systemImage: "viewfinder.circle")
                        .font(.headline)
                        .foregroundStyle(.mint)
                    Spacer()
                    Button {
                        model.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("刷新权限")
                    .disabled(model.requesting != nil)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("拍摄权限")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("选择要验证的权限。每项单独询问，可随时在系统设置中更改。")
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 0) {
                    ForEach(PermissionKind.allCases) { kind in
                        if kind != PermissionKind.allCases.first {
                            Divider()
                        }
                        permissionRow(kind)
                    }
                }
                .padding(.horizontal, 18)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))

                Label {
                    Text("此版本仅在本机检查权限，不会拍摄、录音或上传数据。")
                } icon: {
                    Image(systemName: "lock.shield")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .background(Color(.systemGroupedBackground))
        .tint(.mint)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.enterForeground()
            case .background: model.enterBackground()
            default: break // System permission dialogs can temporarily deactivate the scene.
            }
        }
        .alert("无法打开设置", isPresented: $settingsFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请在系统设置中找到 ViewFinder，检查相应的权限。")
        }
    }

    private func permissionRow(_ kind: PermissionKind) -> some View {
        let status = model.status(for: kind)
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    title(kind)
                    Spacer(minLength: 12)
                    controls(kind, status: status)
                }
                VStack(alignment: .leading, spacing: 8) {
                    title(kind)
                    controls(kind, status: status)
                }
            }
            Text(kind.purpose)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 16)
        .accessibilityElement(children: .contain)
    }

    private func title(_ kind: PermissionKind) -> some View {
        Label(kind.title, systemImage: kind.symbol)
            .font(.headline)
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func controls(_ kind: PermissionKind, status: PermissionStatus) -> some View {
        if model.requesting == kind {
            HStack {
                ProgressView()
                Button("取消等待") { model.cancelRequest() }
                    .accessibilityLabel("取消等待\(kind.title)权限")
            }
            .frame(minHeight: 44)
        } else {
            HStack(spacing: 10) {
                Text(status.label)
                    .font(.footnote)
                    .foregroundStyle(status == .authorized ? Color.mint : .secondary)
                if let action = status.action {
                    Button {
                        if status == .denied {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url) { accepted in settingsFailed = !accepted }
                            }
                        } else {
                            Task { await model.request(kind) }
                        }
                    } label: {
                        Text(action)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(.mint.opacity(0.18), in: Capsule())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(model.requesting != nil)
                    .accessibilityLabel("\(kind.title) · \(action)")
                    .accessibilityIdentifier("permission.\(kind.rawValue)")
                }
            }
            .frame(minHeight: 44)
        }
    }
}

private extension PermissionKind {
    var title: String {
        switch self {
        case .camera: "相机"
        case .microphone: "麦克风"
        case .photoLibrary: "照片"
        case .motion: "运动与健身"
        }
    }

    var symbol: String {
        switch self {
        case .camera: "camera"
        case .microphone: "mic"
        case .photoLibrary: "photo.on.rectangle"
        case .motion: "figure.walk"
        }
    }

    var purpose: String {
        switch self {
        case .camera: "用于取景、拍照和录制视频。"
        case .microphone: "用于录制视频时收音。"
        case .photoLibrary: "仅允许添加照片和视频，不读取相册。"
        case .motion: "验证时短暂开启运动活动更新，不保存活动数据。"
        }
    }
}

private extension PermissionStatus {
    var label: String {
        switch self {
        case .notDetermined: "未询问"
        case .authorized: "已允许"
        case .denied: "已拒绝"
        case .restricted: "系统限制"
        case .unavailable: "设备不可用"
        case .failed: "未能确认"
        }
    }

    var action: String? {
        switch self {
        case .notDetermined: "验证"
        case .denied: "去设置"
        case .failed: "重试"
        case .authorized, .restricted, .unavailable: nil
        }
    }
}
