#if DEBUG
import SwiftUI
import XCTest
@testable import ViewFinder

/// Synthetic coordinates and a labeled mask, never a captured photograph.
final class SubjectHUDTests: XCTestCase {
    @MainActor
    func testSelectedLighthouseKeepsHorizonWithoutASecondDestination() throws {
        for size in [CGSize(width: 480, height: 360), CGSize(width: 360, height: 480)] {
            let w = Int(size.width), h = Int(size.height)
            let seed = CGPoint(x: 0.72, y: 0.45)
            let center = size.width * seed.x, y = size.height * seed.y
            let base = size.height * 0.68
            let tower = CGRect(x: center - 13, y: y + 6, width: 26, height: base - y - 6)
            let roof = CGRect(x: center - 17, y: y - 16, width: 34, height: 10)
            let lamp = CGRect(x: center - 10, y: y - 6, width: 20, height: 12)
            var mask: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_OneComponent8, nil, &mask), 0)
            let buffer = try XCTUnwrap(mask)
            CVPixelBufferLockBaseAddress(buffer, [])
            let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            for row in 0..<h {
                for col in 0..<w {
                    let p = CGPoint(x: col, y: row)
                    let selected = tower.contains(p) || lamp.contains(p) || roof.contains(p)
                    bytes[row * CVPixelBufferGetBytesPerRow(buffer) + col] = selected ? 1 : 0
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let prompts = try XCTUnwrap(SubjectPrompts(seed: seed))
            let maskResult = try XCTUnwrap(prompts.selection(from: buffer, instances: IndexSet(integer: 1)))
            XCTAssertGreaterThan(maskResult.contour.count, 5)
            let observation = SubjectObservation(box: maskResult.box, anchor: seed, contour: maskResult.contour,
                                                 method: maskResult.method)
            let mapping = try XCTUnwrap(PreviewMapping(source: size, viewport: size, mirrored: false))
            let waterline = SceneLine(a: .init(x: 0.03, y: 0.62), b: .init(x: 0.97, y: 0.62), strength: 1)
            let cue = SceneCue(feature: .boundary, edges: [waterline], anchor: .init(x: 0.5, y: 0.62))
            let rendered = ZStack {
                LinearGradient(colors: [Color(red: 0.1, green: 0.26, blue: 0.43),
                                        Color(red: 0.87, green: 0.65, blue: 0.5)],
                               startPoint: .top, endPoint: .bottom)
                Canvas { canvas, s in
                    let sea = CGRect(x: 0, y: s.height * 0.62, width: s.width, height: s.height * 0.38)
                    canvas.fill(Path(sea), with: .color(Color(red: 0.12, green: 0.30, blue: 0.38)))
                    for i in 0..<80 {
                        let rect = CGRect(x: CGFloat(i * 113 % w), y: sea.minY + CGFloat(i * 47 % Int(sea.height)),
                                          width: CGFloat(12 + i % 48), height: 1)
                        canvas.fill(Path(rect), with: .color(.white.opacity(0.13)))
                    }
                    var shore = Path()
                    shore.addLines([.init(x: s.width * 0.47, y: base + 12), .init(x: center, y: base - 4),
                                    .init(x: s.width, y: base - 9), .init(x: s.width, y: base + 33)])
                    shore.closeSubpath()
                    canvas.fill(shore, with: .color(Color(red: 0.13, green: 0.17, blue: 0.21)))
                    canvas.fill(Path(tower), with: .color(.white.opacity(0.87)))
                    canvas.fill(Path(roof), with: .color(.red))
                    canvas.fill(Path(lamp), with: .color(.yellow))
                    for fraction in [0.22, 0.63] {
                        let stripe = CGRect(x: tower.minX, y: tower.minY + tower.height * fraction,
                                            width: tower.width, height: tower.height * 0.17)
                        canvas.fill(Path(stripe), with: .color(.red))
                    }
                    for n in [1.0 / 3, 2.0 / 3] {
                        var grid = Path()
                        grid.move(to: .init(x: s.width * n, y: 0))
                        grid.addLine(to: .init(x: s.width * n, y: s.height))
                        grid.move(to: .init(x: 0, y: s.height * n))
                        grid.addLine(to: .init(x: s.width, y: s.height * n))
                        canvas.stroke(grid, with: .color(.white.opacity(0.44)), lineWidth: 0.7)
                    }
                }
                LandscapeHUD(cue: cue, sky: false, edgesOnly: true,
                             occlusion: mapping.display(maskResult.box)).opacity(0.53)
                SubjectHUD(mapping: mapping, observation: observation, aim: .init(x: 1.0/3, y: 1.0/3), locked: false)
            }.frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: rendered)
            renderer.scale = 2
            let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
            attachment.name = "subject-\(w)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
#endif
