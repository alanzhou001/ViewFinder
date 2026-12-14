#if DEBUG
import AVFoundation
import SwiftUI
import XCTest
@testable import ViewFinder

final class LandscapePhotoLayoutTests: XCTestCase {
    private func fixture(width: Int32 = 4032, height: Int32 = 3024) -> CameraState {
        var state = CameraState()
        state.mode = .photo
        state.isRunning = true
        state.canAnalyze = true
        state.iso = 80
        state.shutter = 1.0 / 250
        state.aperture = 1.8
        state.whiteBalanceTemperature = 5500
        state.focusPosition = 0.58
        state.supportsManualExposure = true
        state.supportsFocus = true
        state.supportsWhiteBalance = true
        state.isoRange = 50...800
        state.shutterRange = 0.00025...1
        state.evRange = -2...2
        state.photoFormats = [.heic, .jpeg]
        state.photoSize = PhotoSize(.init(width: width, height: height))
        let wide = CameraLens(id: "wide", title: "主摄", isFront: false)
        let ultra = CameraLens(id: "ultra", title: "超广角", isFront: false)
        let tele = CameraLens(id: "tele", title: "长焦", isFront: false)
        state.lens = wide
        state.lenses = [ultra, wide, tele]
        state.zoomSources = [
            ZoomSource(lens: ultra, base: 0.5, range: 1...2, secondary: [], relativeOnly: false),
            ZoomSource(lens: wide, base: 1, range: 1...6, secondary: [2], relativeOnly: false),
            ZoomSource(lens: tele, base: 4, range: 1...4, secondary: [], relativeOnly: false)
        ]
        return state
    }

    func testFullHeightOnRegularAndCompactFourThirdsPhotos() throws {
        for (width, height) in [(760, 360), (734, 372), (667, 375), (812, 390)] {
            let size = CGSize(width: width, height: height)
            let layout = try XCTUnwrap(LandscapePhotoLayout(canvas: size, state: fixture()))
            XCTAssertEqual(layout.preview.height, size.height, accuracy: 0.001)
            XCTAssertEqual(layout.preview.width, size.height * 4 / 3, accuracy: 0.001)
            XCTAssertEqual(layout.stage.width + layout.rail, size.width, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(layout.rail, 90)
            XCTAssertLessThanOrEqual(layout.preview.maxX, layout.stage.width + 0.001)
            XCTAssertEqual(layout.compact, width == 667)
            let oldHeight = min(size.height - 48 - 44, (size.width - 161) * 3 / 4)
            XCTAssertGreaterThan(layout.preview.height, oldHeight)
            if width == 760 {
                let growth = pow(layout.preview.height / oldHeight, 2) - 1
                XCTAssertEqual(growth, 0.804, accuracy: 0.001)
            }
        }
    }

    func testWideSourcesFitInsideTheirStageAndPortraitLockDoesNotDoubleRotate() throws {
        let state = fixture(width: 2160, height: 3840)
        for degrees in [-90, 90] {
            let size = PhotoLayout(degrees: degrees).canvas(in: .init(width: 360, height: 760))
            let layout = try XCTUnwrap(LandscapePhotoLayout(canvas: size, state: state))
            XCTAssertEqual(layout.preview.width, 640, accuracy: 0.001)
            XCTAssertEqual(layout.preview.height, 360, accuracy: 0.001)
            XCTAssertTrue(layout.compact)
            for mirrored in [false, true] {
                let mapping = try XCTUnwrap(PreviewMapping(source: CGSize(width: 1920, height: 1080),
                                                           viewport: layout.preview.size, mirrored: mirrored))
                let detail = CGPoint(x: 0.24, y: 0.75)
                let point = mapping.display(detail)
                let tap = try XCTUnwrap(mapping.source(point))
                XCTAssertEqual(tap.x, detail.x, accuracy: 1e-8)
                XCTAssertEqual(tap.y, detail.y, accuracy: 1e-8)
                XCTAssertEqual(mapping.displayTarget(.init(x: 1.0/3, y: 0.5)).x,
                               layout.preview.width * (mirrored ? 2 : 1) / 3, accuracy: 1e-8)
            }
        }
        let short = try XCTUnwrap(LandscapePhotoLayout(canvas: .init(width: 600, height: 375), state: state))
        XCTAssertEqual(short.preview.width, 506, accuracy: 0.001)
        XCTAssertEqual(short.preview.width / short.preview.height, 16.0/9, accuracy: 1e-8)
        XCTAssertEqual(short.preview.midY, 187.5, accuracy: 0.001)
    }

    func testSideControlsStayClearOfExpandedParameterEditorAndTools() throws {
        for height in [320, 345, 360, 390, 430] {
            let canvas = CGSize(width: 667, height: height)
            let layout = try XCTUnwrap(LandscapePhotoLayout(canvas: canvas, state: fixture()))
            XCTAssertGreaterThanOrEqual(layout.sideRange.lowerBound, 5 + 48 + 5)
            XCTAssertLessThanOrEqual(layout.sideRange.upperBound, canvas.height - 5 - 88 - 5)
            XCTAssertGreaterThan(layout.sideRange.upperBound - layout.sideRange.lowerBound, 150)
        }
    }

    func testFloatingUIIsPhotoOnlyAndExcludesLandingAndPortrait() throws {
        var state = fixture()
        let canvas = CGSize(width: 760, height: 360)
        XCTAssertNil(LandscapePhotoLayout(canvas: .zero, state: state))
        XCTAssertNil(LandscapePhotoLayout(canvas: .init(width: 360, height: 760), state: state))
        state.photoSize = nil
        let fallback = try XCTUnwrap(LandscapePhotoLayout(canvas: canvas, state: state))
        XCTAssertEqual(fallback.preview.size, fallback.stage)
        state.isRunning = false
        XCTAssertNil(LandscapePhotoLayout(canvas: canvas, state: state))
        state.isRunning = true
        state.isRecording = true
        XCTAssertNil(LandscapePhotoLayout(canvas: canvas, state: state))
        state.isRecording = false
        state.mode = .video
        XCTAssertNil(LandscapePhotoLayout(canvas: canvas, state: state))
    }

    @MainActor
    func testRenderedCameraUsesTheComputedViewport() async throws {
        let cases: [(String, CGFloat, CGFloat, CameraControls.PreviewState)] = [
            ("760", 760, 360, .row), ("667", 667, 375, .row),
            ("clear", 760, 360, .collapsed), ("editor", 760, 360, .editingISO),
            ("compact", 667, 345, .editingISO), ("568", 568, 320, .editingISO)
        ]
        for (name, width, height, parameters) in cases {
            let size = CGSize(width: width, height: height)
            var state = fixture()
            if parameters == .editingISO { state.zoomFactor = 1.5 }
            if parameters == .collapsed { state.focusLocked = true }
            let layout = try XCTUnwrap(LandscapePhotoLayout(canvas: size, state: state))
            let camera = CameraController(previewState: state)
            let guide = GuideController()
            if width < 760 { guide.sceneGoal = .horizon }
            let probe = SizeProbe()
            let content = CameraView(previewCamera: camera, guide: guide, feed: MeasuredPreview(probe: probe),
                                     parameters: parameters)
                .frame(width: size.width, height: size.height)
                .background(.black)
                .tint(.mint).environment(\.colorScheme, .dark).environment(\.locale, Locale(identifier: "zh_CN"))
            // Menus and the scrolling parameter strip are backed by UIKit.
            // Mount them to measure the actual controls, not image placeholders.
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            let parent = UIViewController()
            window.rootViewController = parent
            window.isHidden = false
            let host = UIHostingController(rootView: content)
            host.safeAreaRegions = []
            parent.addChild(host)
            host.view.frame = CGRect(origin: .zero, size: size)
            parent.view.addSubview(host.view)
            host.didMove(toParent: parent)
            defer { window.isHidden = true }
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
            }
            XCTAssertEqual(image.size, size)
            XCTAssertEqual(probe.size.width, layout.preview.width, accuracy: 0.5)
            XCTAssertEqual(probe.size.height, layout.preview.height, accuracy: 0.5)
            let attachment = XCTAttachment(image: image)
            attachment.name = "landscape-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

private final class SizeProbe { var size = CGSize.zero }

/// Replace only the live camera pixels with a deterministic landscape.
private struct MeasuredPreview: View {
    let probe: SizeProbe
    var body: some View {
        GeometryReader { geometry in
            let _ = probe.size = geometry.size
            Canvas { context, size in
                let w = size.width, h = size.height
                let sky = Gradient(colors: [Color(red: 0.14, green: 0.34, blue: 0.53),
                                            Color(red: 1.0, green: 0.75, blue: 0.51)])
                context.fill(Path(CGRect(origin: .zero, size: size)),
                             with: .linearGradient(sky, startPoint: .zero, endPoint: .init(x: 0, y: h * 0.61)))
                let sun = CGRect(x: 0.63*w, y: 0.32*h, width: h*0.11, height: h*0.11)
                context.fill(Path(ellipseIn: sun), with: .color(.white.opacity(0.9)))
                for layer in 0..<3 {
                    var ridge = Path()
                    ridge.move(to: CGPoint(x: 0, y: h))
                    for index in 0...240 {
                        let x = Double(index) / 240
                        let phase = x * 11 + Double(layer) * 2.1
                        let rise = 0.08 * sin(phase) + 0.04 * sin(phase * 1.9) + 0.009 * sin(phase * 9)
                        let y = 0.47 + Double(layer) * 0.073 + rise
                        ridge.addLine(to: .init(x: x*w, y: y*h))
                    }
                    ridge.addLine(to: .init(x: w, y: h))
                    ridge.closeSubpath()
                    context.fill(ridge, with: .color(Color(red: 0.06, green: 0.19, blue: 0.27).opacity(0.38 + 0.21 * Double(layer))))
                }
                let sea = CGRect(x: 0, y: 0.66*h, width: w, height: 0.34*h)
                context.fill(Path(sea), with: .color(Color(red: 0.17, green: 0.38, blue: 0.47)))
                for i in 0..<110 {
                    let line = CGRect(x: CGFloat(97*i % max(1, Int(w))), y: sea.minY + CGFloat(41*i % max(1, Int(sea.height))),
                                      width: CGFloat(8 + i%48), height: 1)
                    context.fill(Path(line), with: .color(.white.opacity(0.13)))
                }
                for n in [1.0/3, 2.0/3] {
                    var grid = Path()
                    grid.move(to: .init(x: w*n, y: 0))
                    grid.addLine(to: .init(x: w*n, y: h))
                    grid.move(to: .init(x: 0, y: h*n))
                    grid.addLine(to: .init(x: w, y: h*n))
                    context.stroke(grid, with: .color(.white.opacity(0.44)), lineWidth: 0.7)
                }
            }
        }.clipped()
    }
}
#endif
