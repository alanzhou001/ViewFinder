#if DEBUG
import SwiftUI

/// White is measured in the visible frame. Dashed cyan is a composition
/// reference. The amber dots show only the gap between two screen points.
struct LandscapeHUD: View {
    let cue: SceneCue
    let sky: Bool
    var edgesOnly = false
    var occlusion: CGRect?

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            if let occlusion, edgesOnly {
                context.clip(to: Path(occlusion.insetBy(dx: -5, dy: -5)), options: .inverse)
            }
            let cyan = Color(red: 0.21, green: 0.95, blue: 1)
            func screen(_ point: CGPoint) -> CGPoint { .init(x: point.x * w, y: point.y * h) }
            func stroke(_ path: Path, _ color: Color, _ width: CGFloat, _ dash: [CGFloat] = []) {
                let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash)
                var shadow = style
                shadow.lineWidth += 2.5
                context.stroke(path, with: .color(.black.opacity(0.46)), style: shadow)
                context.stroke(path, with: .color(color), style: style)
            }
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ dash: [CGFloat] = []) {
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                stroke(path, color, 1.8, dash)
            }
            func dot(_ center: CGPoint) {
                let rect = CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)
                context.fill(Path(ellipseIn: rect), with: .color(.white))
                stroke(Path(ellipseIn: rect.insetBy(dx: -4, dy: -4)), .white, 1.4)
            }
            func reference(_ center: CGPoint) {
                var corners = Path()
                for x: CGFloat in [-1, 1] {
                    for y: CGFloat in [-1, 1] {
                        corners.move(to: .init(x: center.x + 7 * x, y: center.y + 18 * y))
                        corners.addLine(to: .init(x: center.x + 18 * x, y: center.y + 18 * y))
                        corners.addLine(to: .init(x: center.x + 18 * x, y: center.y + 7 * y))
                    }
                }
                stroke(corners, cyan, 2.4)
            }
            let anchor = screen(cue.anchor)
            for edge in cue.edges { line(screen(edge.a), screen(edge.b), .white) }
            if edgesOnly { return }
            switch cue.feature {
            case .boundary, .intersection:
                let boundary = cue.feature == .boundary
                let target = CGPoint(x: w / 2, y: h * (boundary && sky ? 2 : 1) / 3)
                if boundary {
                    line(.init(x: 0.05 * w, y: target.y), .init(x: 0.95 * w, y: target.y), cyan, [8, 6])
                }
                if hypot(target.x - anchor.x, target.y - anchor.y) > 20 {
                    line(anchor, target, .yellow, [1, 6])
                }
                dot(anchor)
                reference(target)
            case .convergesUp, .convergesDown, .parallel:
                for edge in cue.edges {
                    let a = screen(edge.a), b = screen(edge.b)
                    let mid = (a.x + b.x) / 2
                    line(.init(x: mid, y: max(4, min(a.y, b.y) - 18)),
                         .init(x: mid, y: min(h - 4, max(a.y, b.y) + 18)), cyan, [8, 6])
                    for end in [a, b] where abs(mid - end.x) > 8 {
                        line(end, .init(x: mid, y: end.y), .yellow, [1, 5])
                    }
                }
            case .rays: break
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct SceneSelector: View {
    @Binding var goal: SceneGoal?
    var vertical = false
    var compact = false

    @ViewBuilder var body: some View {
        if compact { compactMenu } else { buttons }
    }

    private var compactMenu: some View {
        Menu {
            ForEach(SceneGoal.allCases) { option in
                Button(option.rawValue) { goal = option }
            }
            Button("关闭风景建筑引导") { goal = nil }
        } label: {
            VStack(spacing: 2) {
                Text(goal?.rawValue ?? "风景")
                Image(systemName: "chevron.down").font(.caption)
            }
            .font(.footnote.bold()).frame(width: 66, height: 48)
            .background(.black.opacity(0.65), in: Capsule())
        }.tint(.cyan)
    }

    private var buttons: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 1)) : AnyLayout(HStackLayout(spacing: 1))
        return layout {
            if let goal {
                ForEach(SceneGoal.allCases) { item in
                    Button { self.goal = item } label: {
                        Text(item.rawValue).padding(.horizontal, 9)
                            .frame(minWidth: vertical ? 58 : nil, minHeight: 34)
                            .foregroundStyle(item == goal ? .black : .white)
                            .background(item == goal ? Color.cyan : Color.clear, in: Capsule())
                    }
                    .accessibilityAddTraits(goal == item ? .isSelected : [])
                }
                Button { self.goal = nil } label: {
                    Image(systemName: "xmark").frame(width: 34, height: 34)
                }.accessibilityLabel("关闭风景建筑引导")
            } else {
                Button { goal = .automatic } label: {
                    Label("风景建筑", systemImage: "mountain.2").padding(.horizontal, 11).frame(minHeight: 34)
                }
            }
        }
        .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        .padding(3).background(.black.opacity(0.7), in: Capsule())
        .tint(.white)
    }
}

struct SceneHint: View {
    let goal: SceneGoal
    let cue: SceneCue?
    @Binding var sky: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: cue == nil ? "viewfinder" : "viewfinder.circle.fill")
                .foregroundStyle(cue == nil ? Color.white : .cyan)
            Text(cue?.message(sky: sky) ?? goal.waiting)
            if cue?.feature == .boundary {
                Button(sky ? "留前景" : "留天空") { sky.toggle() }
                    .foregroundStyle(.cyan).padding(.vertical, 7).padding(.horizontal, 5)
            }
        }
        .font(.footnote.weight(.semibold)).foregroundStyle(.white)
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, 13).frame(minHeight: 35)
        .background(.black.opacity(0.7), in: Capsule())
    }
}
#endif
