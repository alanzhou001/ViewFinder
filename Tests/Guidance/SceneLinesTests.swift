import XCTest
@testable import ViewFinder

final class SceneLinesTests: XCTestCase {
    private struct Frame {
        let w: Int
        let h: Int
        var pixels: [UInt8]

        init(_ width: Int = 192, _ height: Int = 144) {
            w = width
            h = height
            pixels = .init(repeating: 35, count: w * h)
        }

        mutating func stroke(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, radius: Int = 0) {
            let steps = max(abs(x1 - x0), abs(y1 - y0))
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let x = x0 + Int((Double(x1 - x0) * t).rounded())
                let y = y0 + Int((Double(y1 - y0) * t).rounded())
                for row in (y - radius)...(y + radius) where (0..<h).contains(row) {
                    for col in (x - radius)...(x + radius) where (0..<w).contains(col) {
                        pixels[row * w + col] = 225
                    }
                }
            }
        }

        var lines: [SceneLine] { SceneLines.detect(pixels, width: w, height: h) }
    }

    func testRoadHasTwoConvergingEdgesWithoutCopiesOfEachStroke() {
        for radius in [0, 1] {
            var road = Frame()
            road.stroke(12, 140, 95, 48, radius: radius)
            road.stroke(181, 140, 95, 48, radius: radius)
            let lines = road.lines
            XCTAssertEqual(lines.count, 2)
            let tops = lines.map { $0.a.y < $0.b.y ? $0.a : $0.b }
            let bottoms = lines.map { $0.a.y > $0.b.y ? $0.a : $0.b }
            for top in tops {
                XCTAssertEqual(top.x, 0.5, accuracy: 0.035)
                XCTAssertEqual(top.y, 1.0 / 3, accuracy: 0.035)
            }
            XCTAssertTrue(bottoms.contains { $0.x < 0.12 && $0.y > 0.92 })
            XCTAssertTrue(bottoms.contains { $0.x > 0.88 && $0.y > 0.92 })
        }
    }

    func testBuildingSlantedSidesAndCrossingRowsRemainDistinct() {
        var house = Frame()
        house.stroke(10, 130, 30, 22)
        house.stroke(180, 130, 158, 22)
        house.stroke(30, 22, 158, 22)
        house.stroke(18, 84, 172, 84)
        let lines = house.lines
        XCTAssertEqual(lines.count, 4)
        let rows = lines.filter { abs($0.a.y - $0.b.y) < 0.02 && abs($0.a.x - $0.b.x) > 0.58 }
        XCTAssertEqual(rows.count, 2)
        let sides = lines.filter { abs($0.a.y - $0.b.y) > 0.68 }
        XCTAssertTrue(sides.contains { ($0.b.x - $0.a.x) * ($0.b.y - $0.a.y) < 0 })
        XCTAssertTrue(sides.contains { ($0.b.x - $0.a.x) * ($0.b.y - $0.a.y) > 0 })
    }

    func testSlightlyTiltedBoundaryUsesCorrectPixelAspectAndSign() throws {
        var frame = Frame()
        for y in 0..<frame.h {
            for x in 0..<frame.w where y > 54 + x / 22 {
                frame.pixels[y * frame.w + x] = 130
            }
        }
        let lines = frame.lines
        XCTAssertEqual(lines.count, 1)
        let edge = try XCTUnwrap(lines.first)
        let slope = (edge.b.y - edge.a.y) * 144 / ((edge.b.x - edge.a.x) * 192)
        XCTAssertEqual(slope, 1.0 / 22, accuracy: 0.005)
        XCTAssertGreaterThan(abs(edge.b.x - edge.a.x), 0.9)
        XCTAssertGreaterThan(edge.strength, 0.75)
    }

    func testPortraitAndRotatedLandscapeNormalizeAxesSeparately() throws {
        var portrait = Frame(108, 192)
        var landscape = Frame(192, 108)
        portrait.stroke(36, 6, 43, 183)
        landscape.stroke(185, 36, 8, 43)
        let p = try XCTUnwrap(portrait.lines.first)
        let l = try XCTUnwrap(landscape.lines.first)
        let midpointX = (p.a.x + p.b.x) / 2
        XCTAssertEqual(midpointX, 40.0 / 108, accuracy: 0.02)
        XCTAssertEqual((l.a.y + l.b.y) / 2, midpointX, accuracy: 0.03)
        XCTAssertGreaterThan(abs(p.a.y - p.b.y), 0.85)
        XCTAssertGreaterThan(abs(l.a.x - l.b.x), 0.85)
        XCTAssertGreaterThan((p.b.y - p.a.y) * (p.b.x - p.a.x), 0)
        XCTAssertLessThan((l.b.y - l.a.y) * (l.b.x - l.a.x), 0)
    }

    func testUniformWallNoiseAndDiscontinuousMarksAreInsufficient() {
        XCTAssertTrue(SceneLines.detect(.init(repeating: 255, count: 192 * 144), width: 192, height: 144).isEmpty)
        var fragments = Frame()
        for x in stride(from: 5, to: 180, by: 22) { fragments.stroke(x, 50, x + 8, 50) }
        XCTAssertTrue(fragments.lines.isEmpty)
        var noise = Frame()
        var state: UInt64 = 123456
        for i in noise.pixels.indices {
            state = state &* 6364136223846793005 &+ 1
            noise.pixels[i] = UInt8(state >> 56)
        }
        XCTAssertTrue(noise.lines.isEmpty)
    }

    func testLineLimitNormalizedBoundsAndRepeatability() {
        var bars = Frame()
        for x in stride(from: 5, to: 190, by: 8) { bars.stroke(x, 4, x, 140) }
        let lines = bars.lines
        XCTAssertEqual(lines.count, 18)
        XCTAssertEqual(lines, bars.lines)
        XCTAssertEqual(lines.map(\.strength), lines.map(\.strength).sorted(by: >))
        for line in lines {
            XCTAssertTrue((0...1).contains(line.strength))
            for p in [line.a, line.b] {
                XCTAssertTrue((0...1).contains(p.x))
                XCTAssertTrue((0...1).contains(p.y))
            }
        }
    }

    func testRejectsMalformedDimensionsBeforeAllocating() {
        XCTAssertTrue(SceneLines.detect([], width: Int.max, height: Int.max).isEmpty)
        XCTAssertTrue(SceneLines.detect([0], width: -1, height: 0).isEmpty)
        XCTAssertTrue(SceneLines.detect([0], width: 192, height: 108).isEmpty)
    }
}
