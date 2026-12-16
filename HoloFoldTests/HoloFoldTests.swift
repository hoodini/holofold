import XCTest
import simd
@testable import HoloFold

final class HoloFoldTests: XCTestCase {
    private let inner = CGSize(width: 669, height: 951)
    private func table(_ degrees: Float) -> Stage {
        Stage.make(size: inner, fold: CGRect(x: 0, y: 455.5, width: 669, height: 40), hingeDegrees: degrees, metresPerPoint: 0.0001658)
    }
    private func project(_ p: SIMD3<Float>, _ eye: SIMD3<Float>, _ s: Surface) -> SIMD2<Float> {
        let c = OffAxis.matrix(eye: eye, surface: s) * SIMD4(p, 1)
        return SIMD2(c.x, c.y) / c.w
    }

    /// A point on the glass must land on its own pixel from every viewpoint. This is what makes the illusion hold.
    func testPointsOnTheGlassStayPut() {
        for stage in [table(90), table(120), Stage.make(size: inner, fold: nil, hingeDegrees: 180, metresPerPoint: 0.0001658),
                      Stage.make(size: CGSize(width: 951, height: 669), fold: CGRect(x: 455.5, y: 0, width: 40, height: 669), hingeDegrees: 100, metresPerPoint: 0.0001658)] {
            for eye in [stage.restEye, stage.restEye + [0.1, 0.05, -0.05]] {
                for panel in stage.panels {
                    let p = project(panel.surface.point(u: 0.25, v: 0.75), eye, panel.surface)
                    XCTAssertEqual(p.x, -0.5, accuracy: 1e-3)
                    XCTAssertEqual(p.y, -0.5, accuracy: 1e-3)
                }
            }
        }
    }

    /// An object seen across the fold must not break: where the sight line crosses the fold, both halves agree.
    func testHalvesAgreeAtTheFold() {
        let stage = table(100), eye = stage.restEye + [0.06, 0.02, 0]
        let onFold = SIMD3<Float>(0.02, 0, 0)
        for t in [Float(0.6), 1.5] {
            let p = eye + (onFold - eye) * t
            let wall = project(p, eye, stage.panels[0].surface), floor = project(p, eye, stage.panels[1].surface)
            XCTAssertEqual(wall.x, floor.x, accuracy: 1e-3)
            XCTAssertEqual(wall.y, -1, accuracy: 1e-3)
            XCTAssertEqual(floor.y, 1, accuracy: 1e-3)
        }
    }

    func testPanelsFaceTheViewer() {
        for degrees in stride(from: Float(60), through: 170, by: 10) {
            let stage = table(degrees)
            XCTAssertGreaterThan(simd_dot(stage.panels[1].surface.normal, stage.restEye), 0)
            if degrees <= 130 { XCTAssertGreaterThan(simd_dot(stage.panels[0].surface.normal, stage.restEye), 0) }
        }
        let right = table(90).panels[0].surface.normal
        XCTAssertEqual(right.z, 1, accuracy: 1e-5)
    }

    func testPhysicalSizeMatchesTheDevice() {
        // devicectl reports the inner display as 4.3674 x 6.2093 inches.
        let stage = Stage.make(size: inner, fold: nil, hingeDegrees: 180, metresPerPoint: 0.0001658)
        XCTAssertEqual(stage.width, 4.3674 * 0.0254, accuracy: 0.0003)
        XCTAssertEqual(stage.height, 6.2093 * 0.0254, accuracy: 0.0003)
    }

    func testFilterCalmsNoiseAndFollowsMovement() {
        var still = EyeFilter(), worst: Float = 0
        for i in 0..<90 {
            let noise: Float = i.isMultiple(of: 2) ? 0.002 : -0.002
            let out = still([noise, 0, 0.35], at: Double(i) / 30)
            if i > 30 { worst = max(worst, abs(out.x)) }
        }
        XCTAssertLessThan(worst, 0.0012)
        var moving = EyeFilter(), last: Float = 0
        for i in 0..<30 { last = moving([Float(i) * 0.01, 0, 0.35], at: Double(i) / 30).x }
        XCTAssertEqual(last, 0.29, accuracy: 0.02)
    }

    func testPictureMovesToTheOpenEye() {
        var eye = OpenEye(), share: Float = 0
        for i in 0..<60 { share = eye(left: 0.25, right: i % 30 < 4 ? 0.06 : 0.22) }
        XCTAssertEqual(share, 0.5, accuracy: 0.001, "a blink must not move the picture")
        for _ in 0..<60 { share = eye(left: 0.25, right: 0.08) }
        XCTAssertEqual(share, 0, accuracy: 0.01)
        for _ in 0..<60 { share = eye(left: 0.25, right: 0.24) }
        XCTAssertEqual(share, 0.5, accuracy: 0.01)
    }

    func testDepthEdgesBecomeClean() {
        var ramp = Plane(width: 20, height: 3)
        for y in 0..<3 { for x in 0..<20 { ramp.values[y * 20 + x] = min(max((Float(x) - 8) / 4, 0), 1) } }
        ramp.sharpenEdges()
        XCTAssertTrue(ramp.values.allSatisfy { $0 < 0.01 || $0 > 0.99 })
        XCTAssertEqual(ramp.tears().values.prefix(20).filter { $0 == 1 }.count, 2)
    }
}
