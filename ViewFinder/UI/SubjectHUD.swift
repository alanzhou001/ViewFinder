import SwiftUI

/// 2D image composition only. The cross is the selected detail on the subject,
/// never a physical lens direction. The dotted gap has no arrowhead.
struct SubjectHUD: View {
    let mapping: PreviewMapping
    let observation: SubjectObservation
    let aim: CGPoint?
    let locked: Bool

    var body: some View {
        Canvas { canvas, size in
            guard let rect = observation.box, let seed = observation.anchor else { return }
            let anchor = mapping.display(seed)
            let screen = CGRect(origin: .zero, size: size)
            guard screen.contains(anchor) else { return }
            let bounds = mapping.display(rect)
            let cyan = Color(red: 0.20, green: 0.95, blue: 1)
            func stroke(_ path: Path, _ color: Color, width: CGFloat = 1.8, dash: [CGFloat] = []) {
                let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash)
                var shadow = style
                shadow.lineWidth += 2.4
                canvas.stroke(path, with: .color(.black.opacity(0.50)), style: shadow)
                canvas.stroke(path, with: .color(color), style: style)
            }
            func brackets(_ box: CGRect, length: CGFloat) -> Path {
                var p = Path()
                let d = min(length, box.width * 0.25, box.height * 0.25)
                for u: CGFloat in [-1, 1] {
                    for v: CGFloat in [-1, 1] {
                        let x = box.midX + u * box.width / 2, y = box.midY + v * box.height / 2
                        p.move(to: .init(x: x, y: y - d * v))
                        p.addLine(to: .init(x: x, y: y))
                        p.addLine(to: .init(x: x - d * u, y: y))
                    }
                }
                return p
            }
            if observation.contour.count >= 3 {
                var shape = Path()
                shape.addLines(observation.contour.map(mapping.display))
                shape.closeSubpath()
                canvas.fill(shape, with: .color(.white.opacity(0.08)))
                stroke(shape, .white.opacity(0.75), width: 1)
            }
            stroke(brackets(bounds.insetBy(dx: -3, dy: -3), length: 12), .white)
            if let aim {
                let end = mapping.displayTarget(aim)
                let dx = end.x - anchor.x, dy = end.y - anchor.y
                let distance = hypot(dx, dy)
                if distance > 35 {
                    let u = dx / distance, v = dy / distance
                    var path = Path()
                    path.move(to: CGPoint(x: anchor.x + u * 12, y: anchor.y + v * 12))
                    path.addLine(to: CGPoint(x: end.x - u * 20, y: end.y - v * 20))
                    stroke(path, .yellow, width: 2.4, dash: [1, 6])
                }
                let zone = CGRect(x: end.x - 21, y: end.y - 21, width: 42, height: 42)
                stroke(brackets(zone, length: 11), cyan, width: locked ? 3 : 2.4, dash: [6, 3])
                if distance > 12 {
                    var diamond = Path()
                    diamond.addLines([CGPoint(x: end.x, y: end.y - 4), CGPoint(x: end.x + 4, y: end.y),
                                      CGPoint(x: end.x, y: end.y + 4), CGPoint(x: end.x - 4, y: end.y)])
                    diamond.closeSubpath()
                    stroke(diamond, cyan)
                }
            }
            var cross = Path()
            for direction: CGFloat in [-1, 1] {
                cross.move(to: CGPoint(x: anchor.x + 3 * direction, y: anchor.y))
                cross.addLine(to: CGPoint(x: anchor.x + 9 * direction, y: anchor.y))
                cross.move(to: CGPoint(x: anchor.x, y: anchor.y + 3 * direction))
                cross.addLine(to: CGPoint(x: anchor.x, y: anchor.y + 9 * direction))
            }
            stroke(cross, .white)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
