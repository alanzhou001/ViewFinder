import CoreGraphics

/// All dimensions are local to the orientation-corrected safe canvas. Neither
/// the toolbar height nor the parameter editor participates in the photo fit.
struct LandscapePhotoLayout {
    static let regularRail: CGFloat = 161
    let rail: CGFloat
    let stage: CGSize
    let preview: CGRect

    // The top row uses 48 pt, the bottom editor at most 88 pt. Leave
    // 5 pt of edge padding and 5 pt of clearance next to each row.
    var sideRange: Range<CGFloat> { 58..<max(58, stage.height - 98) }

    var compact: Bool { rail < Self.regularRail }

    init?(canvas: CGSize, state: CameraState) {
        guard state.mode == .photo, state.isRunning, !state.isRecording,
              canvas.width.isFinite, canvas.height.isFinite, canvas.width > canvas.height,
              canvas.height > 0 else { return nil }
        let aspect: CGFloat?
        if let size = state.photoSize, min(size.width, size.height) > 0 {
            aspect = CGFloat(max(size.width, size.height)) / CGFloat(min(size.width, size.height))
        } else {
            aspect = nil
        }

        let room = canvas.width - (aspect ?? 1) * canvas.height
        // Use a menu rail if the regular rail would push the zoom buttons onto the image.
        rail = min(canvas.width, room >= Self.regularRail + 64 ? Self.regularRail : 94)
        stage = CGSize(width: max(0, canvas.width - rail), height: canvas.height)
        guard let aspect else {
            preview = CGRect(origin: .zero, size: stage)
            return
        }
        let height = min(stage.height, stage.width / aspect)
        let width = height * aspect
        let spare = max(0, stage.width - width)
        // Prefer unused space on the zoom side before overlaying the photo.
        let leading = min(spare, max(64, spare / 2))
        preview = CGRect(x: leading, y: (stage.height - height) / 2, width: width, height: height)
    }
}
