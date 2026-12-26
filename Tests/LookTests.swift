import XCTest

final class LookTests: XCTestCase {
    private let strong = Look(
        warmth: 0.035, shadowLift: 0.3, highlightRolloff: 0.2, contrast: 0.4,
        fade: 0.02, saturation: 0.06, vibrance: 0.2
    )

    func testNeutralLookKeepsColors() {
        let color = SIMD3<Float>(0.8, 0.5, 0.2)
        let result = Look().apply(to: color)
        XCTAssertEqual(result.x, color.x, accuracy: 0.001)
        XCTAssertEqual(result.y, color.y, accuracy: 0.001)
        XCTAssertEqual(result.z, color.z, accuracy: 0.001)
    }

    func testBrighterInputNeverGetsDarker() {
        var previous: Float = -1
        for step in 0...200 {
            let value = Float(step) / 200
            let light = Look.luma(strong.apply(to: SIMD3<Float>(repeating: value)))
            XCTAssertGreaterThanOrEqual(light, previous - 0.0001)
            previous = light
        }
    }

    func testWhiteStaysWhite() {
        let white = strong.apply(to: SIMD3<Float>(1, 1, 1))
        XCTAssertEqual(white.x, 1, accuracy: 0.001)
        XCTAssertEqual(white.y, 1, accuracy: 0.001)
        XCTAssertEqual(white.z, 1, accuracy: 0.001)
    }

    func testCubeSizeAndRedFirstOrder() {
        let values = Look().makeCube().withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(values.count, Look.cubeSize * Look.cubeSize * Look.cubeSize * 4)
        // Вторая ячейка: красный вырос на один шаг, зелёный и синий на нуле.
        XCTAssertEqual(values[4], 1 / Float(Look.cubeSize - 1), accuracy: 0.001)
        XCTAssertEqual(values[5], 0, accuracy: 0.001)
        XCTAssertEqual(values[6], 0, accuracy: 0.001)
    }
}
