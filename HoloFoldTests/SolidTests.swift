import XCTest
import simd
@testable import HoloFold

final class SolidTests: XCTestCase {
    /// The whole figure must land on glass, from the middle and while leaning, in every pose. A cut edge ends the illusion.
    func testFiguresAreNeverCutOff() {
        let box: [SIMD3<Float>] = [-0.5, 0.5].flatMap { x in [Float(0), 1].flatMap { y in [Float(-0.4), 0.4].map { SIMD3(x, y, $0) } } }
        let size = CGSize(width: 669, height: 951), turned = CGSize(width: 951, height: 669)
        let stages = [Stage.make(size: size, fold: CGRect(x: 0, y: 455.5, width: 669, height: 40), hingeDegrees: 100, metresPerPoint: 0.0001658),
                      Stage.make(size: turned, fold: CGRect(x: 455.5, y: 0, width: 40, height: 669), hingeDegrees: 110, metresPerPoint: 0.0001658),
                      Stage.make(size: size, fold: nil, hingeDegrees: 180, metresPerPoint: 0.0001658)]
        for stage in stages {
            for angle in stride(from: Float(0), to: 6.2, by: 0.7) {
                let place = SolidPlace.fit(box, angle: angle, lift: 0, stage: stage, depth: 1, swing: SolidPlace.swing)
                XCTAssertGreaterThan(place.scale, 0.02)
                for x in [Float(-0.05), 0, 0.05] {
                    for (p, turn) in box.flatMap({ p in [-SolidPlace.swing, 0, SolidPlace.swing].map { (p, angle + $0) } }) {
                        let q = SIMD3(p.x * cos(turn) + p.z * sin(turn), p.y, -p.x * sin(turn) + p.z * cos(turn)) * place.scale + place.foot
                        XCTAssertTrue(stage.panels.contains { panel in
                            let c = OffAxis.matrix(eye: stage.restEye + [x, 0, 0], surface: panel.surface) * SIMD4(q, 1)
                            return abs(c.x) <= c.w * 1.001 && abs(c.y) <= c.w * 1.001
                        }, "\(stage.pose) angle \(angle) lean \(x)")
                    }
                }
            }
        }
    }

    func testEveryFigureLoads() throws {
        for solid in Solid.all {
            let mesh = try SolidMesh(solid, device: HoloRenderer.shared.device)
            XCTAssertGreaterThan(mesh.indexCount, 30_000, solid.id)
            XCTAssertNotNil(Bundle.main.url(forResource: "\(solid.id)-card", withExtension: "jpg"), solid.id)
        }
    }

    func testOldHologramsStillOpen() throws {
        let look = try JSONDecoder().decode(Look.self, from: Data(#"{"style":1,"isolated":true,"depth":0.5}"#.utf8))
        XCTAssertFalse(look.glasses)
    }
}
