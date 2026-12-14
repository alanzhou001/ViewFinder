import SwiftUI

/// Screen-space motion of the phone, kept separate from the subject's path.
struct PhotoTurnHUD: View {
    let turn: PhotoTurn?
    let aligned: Bool
    let target: CGPoint

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            if aligned || turn != nil {
                let ink = aligned ? Color.mint : .yellow
                if aligned {
                    Circle().trim(from: 0.04, to: 0.96)
                        .stroke(ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-75))
                        .frame(width: 52, height: 52).shadow(color: .black.opacity(0.8), radius: 2)
                        .position(target)
                }
                HStack(spacing: 8) {
                    if aligned {
                        Image(systemName: "checkmark.circle.fill")
                        Text("已对准")
                    } else if let turn {
                        Image(systemName: turn.symbol).fontWeight(.heavy)
                        Text("手机" + turn.direction)
                        Text(String(format: "%.1f°", abs(turn.degrees))).monospacedDigit()
                    }
                }
                .font(.headline).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 15).padding(.vertical, 9)
                .background(.black.opacity(0.77), in: Capsule())
                .overlay(Capsule().stroke(ink.opacity(0.6), lineWidth: 1))
                .accessibilityElement(children: .combine)
                .position(x: size.width / 2, y: size.height * (target.y < size.height * 0.46 ? 0.64 : 0.28))
            }
        }.allowsHitTesting(false)
    }
}
