import SwiftUI

struct CameraLanding: View {
    let status: PermissionStatus
    let error: String?
    let locked: Bool
    let openCamera: () -> Void
    let openEditor: () -> Void

    private var title: String {
        if locked { return "拍摄参数已变化" }
        switch status {
        case .authorized: return error == nil ? "正在连接相机" : "取景已暂停"
        case .unavailable: return "当前设备没有可用相机"
        case .restricted: return "相机访问受限"
        case .denied: return "相机访问已关闭"
        default: return "从取景开始"
        }
    }

    private var detail: String {
        if let error { return error }
        switch status {
        case .authorized: return "正在检查镜头和可用格式。"
        case .unavailable, .restricted: return "仍可导入照片，在本机调整光色并另存副本。"
        case .denied: return "可在系统设置中允许相机访问。"
        default: return "允许相机访问后，轻点取景画面选择主体。\n拍摄辅助只在本机运行。"
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let landscape = proxy.size.width > proxy.size.height
            let layout = landscape ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 18))
            layout {
                FinderArtwork()
                    .aspectRatio(1.18, contentMode: .fit)
                    .frame(maxWidth: landscape ? proxy.size.width * 0.42 : 360,
                           maxHeight: landscape ? proxy.size.height * 0.82 : proxy.size.height * 0.44)
                VStack(spacing: 20) {
                    VStack(spacing: 10) {
                        Text(title).font(.title2.bold()).minimumScaleFactor(0.75)
                        Text(detail).foregroundStyle(.secondary).font(.subheadline)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(spacing: 6) {
                        if status != .unavailable && status != .restricted {
                            Button(action: openCamera) {
                                Label(locked ? "解除参数锁并重试" : status == .denied ? "查看相机权限" :
                                        status == .authorized ? "重新连接" : "启用相机", systemImage: "camera.fill")
                            }
                            .buttonStyle(LandingAction())
                            .disabled(status == .authorized && error == nil && !locked)
                        }
                        Button(action: openEditor) {
                            Label("导入照片调色", systemImage: "camera.filters")
                        }.buttonStyle(LandingAction(primary: status == .unavailable || status == .restricted))
                    }.frame(maxWidth: 284)
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct LandingAction: ButtonStyle {
    var primary = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline)
            .foregroundStyle(primary ? Color.black : .white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(primary ? Color.mint : Color.white.opacity(0.07), in: Capsule())
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private struct FinderArtwork: View {
    var body: some View {
        Canvas { c, size in
            let w = size.width, h = size.height
            let bounds = CGRect(origin: .zero, size: size)
            let box = bounds.insetBy(dx: w * 0.14, dy: h * 0.13)
            let clip = Path(roundedRect: box, cornerRadius: 16)
            var sky = c
            sky.clip(to: clip)
            sky.fill(clip, with: .linearGradient(Gradient(colors: [
                Color(red: 0.025, green: 0.11, blue: 0.14),
                Color(red: 0.08, green: 0.35, blue: 0.36),
                Color(red: 0.68, green: 0.84, blue: 0.7)
            ]), startPoint: .init(x: 0, y: box.minY), endPoint: .init(x: 0, y: box.maxY)))
            let sun = CGPoint(x: box.minX + box.width * 2 / 3, y: box.minY + box.height / 3)
            sky.fill(Path(ellipseIn: CGRect(x: sun.x - w * 0.067, y: sun.y - w * 0.067, width: w * 0.134, height: w * 0.134)),
                     with: .color(Color(red: 0.99, green: 0.89, blue: 0.65)))
            let peaks: [[CGFloat]] = [
                [0.55,0.52,0.56,0.49,0.53,0.46,0.41,0.45,0.5,0.51,0.45,0.42,0.48],
                [0.48,0.43,0.36,0.4,0.47,0.5,0.56,0.64,0.68,0.69,0.65,0.6,0.54],
                [0.72,0.68,0.62,0.67,0.65,0.7,0.66,0.63,0.59,0.51,0.53,0.47,0.45],
                [0.53,0.57,0.56,0.61,0.67,0.72,0.74,0.78,0.75,0.71,0.68,0.67,0.64]
            ]
            for (index, ridge) in peaks.enumerated() {
                var path = Path()
                path.move(to: .init(x: box.minX, y: h))
                for (n, y) in ridge.enumerated() {
                    path.addLine(to: .init(x: box.minX + box.width * CGFloat(n) / CGFloat(ridge.count - 1), y: y * h))
                }
                path.addLine(to: .init(x: box.maxX, y: h))
                path.closeSubpath()
                let t = Double(4 - index)
                sky.fill(path, with: .color(Color(red: 0.019 * t, green: 0.111 * t, blue: 0.106 * t + 0.018)))
            }
            var guide = Path()
            for v in [1.0 / 3, 2.0 / 3] {
                let x = box.minX + box.width * v, y = box.minY + box.height * v
                guide.move(to: .init(x: x, y: box.minY))
                guide.addLine(to: .init(x: x, y: box.maxY))
                guide.move(to: .init(x: box.minX, y: y))
                guide.addLine(to: .init(x: box.maxX, y: y))
            }
            sky.stroke(guide, with: .color(.white.opacity(0.24)), lineWidth: 0.6)
            for x in [-1.0, 1.0] {
                for y in [-1.0, 1.0] {
                    var mark = Path()
                    let corner = CGPoint(x: w / 2 + x * (box.width / 2 + 8), y: h / 2 + y * (box.height / 2 + 8))
                    mark.move(to: .init(x: corner.x - 31 * x, y: corner.y))
                    mark.addQuadCurve(to: .init(x: corner.x, y: corner.y - 31 * y), control: corner)
                    c.stroke(mark, with: .color(.mint), style: .init(lineWidth: 2.4, lineCap: .round))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
