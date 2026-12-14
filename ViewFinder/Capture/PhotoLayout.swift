import UIKit

/// Resolve quarter turns from the active sensor's own orientation table.
/// Positive turns rotate SwiftUI clockwise. A system turn already applied by
/// the window must not be applied again inside the viewfinder.
struct PhotoLayout: Equatable {
    static let axes: [UIInterfaceOrientation] = [.portrait, .landscapeRight, .portraitUpsideDown, .landscapeLeft]
    let degrees: Int
    var swapsAxes: Bool { abs(degrees) == 90 }

    static func resolve(interface: UIInterfaceOrientation, capture: CGFloat,
                        angle: (UIInterfaceOrientation) -> CGFloat) -> PhotoLayout? {
        guard let host = axes.firstIndex(of: interface), capture.isFinite else { return nil }
        let matches = axes.indices.filter { index in
            let difference = angle(axes[index]) - capture
            return difference.isFinite && abs(difference.remainder(dividingBy: 360)) < 0.001
        }
        guard matches.count == 1, let target = matches.first else { return nil }
        let turns = (target - host + 4) % 4
        return PhotoLayout(degrees: turns == 3 ? -90 : turns * 90)
    }

    func canvas(in window: CGSize) -> CGSize {
        swapsAxes ? CGSize(width: window.height, height: window.width) : window
    }
}

extension CameraState {
    var effectiveLayout: PhotoLayout {
        isRunning && mode == .photo ? photoLayout : PhotoLayout(degrees: 0)
    }
}
