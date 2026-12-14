import SwiftUI
import UIKit

/// Keep UIKit's cumulative pinch scale and one immutable starting factor for
/// the lifetime of the gesture, including the last ended or cancelled event.
struct PhotoGestures: UIViewRepresentable {
    let camera: CameraController
    let onTap: (CGPoint) -> Void
    var onHold: ((UIGestureRecognizer.State, CGPoint) -> Void)?

    func makeUIView(context: Context) -> GestureSurface {
        GestureSurface(frame: .zero)
    }

    func updateUIView(_ view: GestureSurface, context: Context) {
        view.camera = camera
        view.onTap = onTap
        view.onHold = onHold
        view.hold.isEnabled = onHold != nil
        view.pinch.isEnabled = camera.state.zoomRange != nil
    }

    static func dismantleUIView(_ view: GestureSurface, coordinator: ()) {
        view.cancel()
        view.onTap = nil
        view.onHold = nil
    }
}

final class GestureSurface: UIView {
    weak var camera: CameraController?
    var onTap: ((CGPoint) -> Void)?
    var onHold: ((UIGestureRecognizer.State, CGPoint) -> Void)?
    let hold = UILongPressGestureRecognizer()
    private var gesture: ZoomGesture?
    let pinch = UIPinchGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        pinch.addTarget(self, action: #selector(changeZoom(_:)))
        addGestureRecognizer(pinch)
        hold.minimumPressDuration = 0.36
        hold.numberOfTouchesRequired = 1
        hold.addTarget(self, action: #selector(held(_:)))
        addGestureRecognizer(hold)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.require(toFail: pinch)
        tap.require(toFail: hold)
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func held(_ input: UILongPressGestureRecognizer) {
        if gesture == nil { onHold?(input.state, input.location(in: self)) }
    }

    @objc private func tapped(_ input: UITapGestureRecognizer) {
        if input.state == .ended, gesture == nil { onTap?(input.location(in: self)) }
    }

    @objc private func changeZoom(_ input: UIPinchGestureRecognizer) {
        guard let camera else { return }
        switch input.state {
        case .began:
            cancel()
            gesture = ZoomGesture(state: camera.state)
        case .changed, .ended:
            break
        default:
            cancel()
            return
        }
        guard let gesture else { return }
        let last = input.state == .ended
        camera.zoom(gesture, scale: Double(input.scale), ended: last)
        if last { self.gesture = nil }
    }

    func cancel() {
        if let gesture { camera?.cancelZoom(gesture) }
        gesture = nil
    }
}
