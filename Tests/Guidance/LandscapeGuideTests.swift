#if DEBUG
import AVFoundation
import SwiftUI
import XCTest
@testable import ViewFinder

final class LandscapeGuideTests: XCTestCase {
    private func line(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> SceneLine {
        SceneLine(a: .init(x: ax / 1200, y: ay / 900), b: .init(x: bx / 1200, y: by / 900), strength: 0.9)
    }

    private func analyze(_ edges: [SceneLine], _ goal: SceneGoal = .automatic) -> SceneCue? {
        LandscapeGuide.evaluate(edges, aspect: 4 / 3, goal: goal)
    }

    func testBoundaryRequiresSingleCredibleHeightAndNoSemanticClaim() throws {
        let rail = line(100, 330, 1100, 330)
        let cue = try XCTUnwrap(analyze([rail]))
        XCTAssertEqual(cue.feature, .boundary)
        XCTAssertEqual(cue.anchor.y, 330 / 900, accuracy: 0.0001)
        XCTAssertNotEqual(cue.message(sky: true), cue.message(sky: false))
        XCTAssertNil(analyze([rail], .leading))
        XCTAssertNil(analyze([rail, line(0, 500, 1200, 500)]))
        XCTAssertNil(analyze([line(0, 400, 300, 400)]))
        XCTAssertNil(analyze([line(.nan, 330, 810, 330)]))
    }

    func testConvergenceAndCommonSlantAreDifferent() {
        let up = [line(250, 750, 400, 150), line(950, 750, 800, 150)]
        XCTAssertEqual(analyze(up)?.feature, .convergesUp)
        XCTAssertNil(analyze(up, .leading))
        XCTAssertEqual(analyze([line(250, 150, 400, 750), line(950, 150, 800, 750)])?.feature, .convergesDown)
        XCTAssertEqual(analyze([line(350, 150, 410, 750), line(850, 150, 910, 750)])?.feature, .parallel)
        XCTAssertNil(analyze([up[0]]))
    }

    func testThirdRaySupportsIntersectionButNotWhenItMissesOrCrosses() throws {
        let two = [line(120, 800, 420, 550), line(1120, 800, 920, 550)]
        XCTAssertEqual(analyze(two)?.feature, .rays)
        let result = try XCTUnwrap(analyze(two + [line(820, 800, 770, 550)]))
        XCTAssertEqual(result.feature, .intersection)
        XCTAssertEqual(result.anchor.x, 0.60, accuracy: 0.001)
        XCTAssertEqual(result.anchor.y, 1 / 3, accuracy: 0.001)
        XCTAssertEqual(analyze(two + [line(820, 800, 820, 550)])?.feature, .rays)
        XCTAssertNil(analyze([line(120, 800, 1100, 100), line(1120, 800, 100, 100)], .leading))
    }

    func testGateRejectsChangeMissingEvidenceDuplicatesAndStaleResults() throws {
        let a = try XCTUnwrap(analyze([line(0, 330, 1100, 330)]))
        let b = try XCTUnwrap(analyze([line(0, 550, 1100, 550)]))
        var gate = SceneGate()
        XCTAssertNil(gate.accept(a, time: 1))
        XCTAssertEqual(gate.accept(a, time: 1.1), a)
        XCTAssertNil(gate.accept(a, time: 1.1))
        XCTAssertNil(gate.accept(b, time: 1.2))
        XCTAssertNil(gate.accept(nil, time: 1.3))
        XCTAssertNil(gate.accept(b, time: 1.4))
        XCTAssertNil(gate.accept(b, time: 1.601))
        XCTAssertEqual(gate.accept(b, time: 1.7), b)
    }

    func testLineFlippingAcrossSameCenterRequiresNewConfirmation() throws {
        let a = try XCTUnwrap(analyze([line(120, 387, 1080, 513)]))
        let b = try XCTUnwrap(analyze([line(120, 513, 1080, 387)]))
        var gate = SceneGate()
        XCTAssertNil(gate.accept(a, time: 1))
        XCTAssertNil(gate.accept(b, time: 1.1))
        XCTAssertEqual(gate.accept(b, time: 1.2), b)
    }

    @MainActor
    func testSceneRequiresOptInRearPhotoAndMatchingOrientation() async throws {
        let guide = GuideController()
        var camera = CameraState()
        camera.isRunning = true
        camera.canAnalyze = true
        camera.lens = CameraLens(id: "wide", title: "标准", isFront: false)
        guide.viewport = .init(width: 390, height: 520)
        XCTAssertNil(guide.sceneRequest(camera))
        guide.sceneGoal = .automatic
        let request = try XCTUnwrap(guide.sceneRequest(camera))
        camera.configurationID += 1
        XCTAssertNotEqual(guide.sceneRequest(camera), request)
        camera.captureRotationAngle = 0
        XCTAssertNil(guide.sceneRequest(camera))
        camera.captureRotationAngle = camera.rotationAngle
        camera.mode = .video
        XCTAssertNil(guide.sceneRequest(camera))
        camera.mode = .photo
        guide.mode = .quick
        XCTAssertNil(guide.sceneRequest(camera))
        guide.mode = .guide
        guide.enabled = false
        XCTAssertNil(guide.sceneRequest(camera))
        guide.enabled = true
        camera.lens = CameraLens(id: "front", title: "前摄", isFront: true)
        XCTAssertNil(guide.sceneRequest(camera))
    }

    private func bgra(_ data: [UInt8], _ width: Int, _ height: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<height {
            let row = base.advanced(by: CVPixelBufferGetBytesPerRow(buffer) * y).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let value = data[y * width + x]
                row[x * 4] = value
                row[x * 4 + 1] = value
                row[x * 4 + 2] = value
                row[x * 4 + 3] = 255
            }
        }
        return buffer
    }

    func testOnlyVisibleCropContributesToGuidance() throws {
        let request = SceneRequest(goal: .horizon, viewport: CGSize(width: 160, height: 90), configuration: 1)
        let w = 193, h = 193
        let hidden = try bgra((0..<(w * h)).map { $0 / w < 30 ? 255 : 0 }, w, h)
        XCTAssertNil(request.analyze(hidden))
        let visible = try bgra((0..<(w * h)).map { $0 / w < 70 ? 255 : 0 }, w, h)
        let result = try XCTUnwrap(request.analyze(visible))
        XCTAssertEqual(result.anchor.y, 0.255, accuracy: 0.02)
    }

    @MainActor
    func testRenderedPhotoGuidanceInBothOrientations() async throws {
        typealias Fixture = (Int, Int) -> [UInt8]
        let fixtures: [(String, Fixture, SceneCue.Feature)] = [
            ("shore", SceneFixtures.shore, .boundary),
            ("facade", SceneFixtures.facade, .convergesUp),
            ("street", SceneFixtures.street, .intersection)
        ]
        for (name, make, expected) in fixtures {
            for (w, h) in [(192, 144), (144, 192)] {
                let pixels = make(w, h)
                let request = SceneRequest(goal: .automatic, viewport: .init(width: w, height: h), configuration: 42)
                let cue = try XCTUnwrap(request.analyze(bgra(pixels, w, h)), "\(name) \(w)")
                XCTAssertEqual(cue.feature, expected, "\(name) \(w)")
                let width = w * 4, height = h * 4
                let provider = try XCTUnwrap(CGDataProvider(data: Data(make(width, height)) as CFData))
                let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8,
                    bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil,
                    shouldInterpolate: false, intent: .defaultIntent))
                let framing = ZStack {
                    Image(decorative: image, scale: 2).resizable()
                    LandscapeHUD(cue: cue, sky: false)
                }.frame(width: CGFloat(w * 2), height: CGFloat(h * 2))
                let hint = SceneHint(goal: .automatic, cue: cue, sky: .constant(false))
                let scene = VStack(spacing: 6) {
                    if w > h {
                        hint
                        HStack(spacing: 8) {
                            framing
                            SceneSelector(goal: .constant(.automatic), vertical: true)
                        }
                    } else {
                        framing.overlay {
                            VStack {
                                hint
                                Spacer()
                                SceneSelector(goal: .constant(.automatic))
                            }.padding(8)
                        }
                    }
                }.background(.black).environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: scene)
                renderer.scale = 2
                let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
                attachment.name = "\(name)-\(w)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
#endif
