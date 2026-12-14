import AVKit
import SwiftUI

/// Keep the interaction on the stable root, so a button held across a layout
/// update is not delivered to a second preview. No interaction in video mode.
struct PhotoCaptureButtons: ViewModifier {
    let enabled: Bool
    let capture: () -> Void
    @State private var primary = PhotoPress()
    @State private var secondary = PhotoPress()

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onCameraCaptureEvent(isEnabled: enabled, primaryAction: { event in
                if primary.consume(event.phase, enabled: enabled) { capture() }
            }, secondaryAction: { event in
                if secondary.consume(event.phase, enabled: enabled) { capture() }
            })
            .onChange(of: enabled) { _, active in
                if !active {
                    primary = PhotoPress()
                    secondary = PhotoPress()
                }
            }
        } else {
            content
        }
    }
}

struct PhotoPress {
    private var held = false

    @available(iOS 17.2, *)
    mutating func consume(_ phase: AVCaptureEventPhase, enabled: Bool) -> Bool {
        guard enabled else { held = false; return false }
        switch phase {
        case .began: held = true
        case .ended:
            let fire = held
            held = false
            return fire
        case .cancelled: held = false
        @unknown default: held = false
        }
        return false
    }
}
