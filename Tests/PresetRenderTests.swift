import CoreImage
import XCTest

/// Прогоняет пресеты через настоящий Core Image.
final class PresetRenderTests: XCTestCase {
    private let context = Rendering.makeContext()
    private let frame = CGRect(x: 0, y: 0, width: 64, height: 48)

    func testAllKernelsCompile() {
        let expected: Set<String> = ["kadrClarity", "kadrSky", "kadrNormalize", "kadrLights", "kadrFinish"]
        XCTAssertEqual(Set(SceneEffects.kernels.keys), expected)
    }

    func testFrameSizeIsKept() {
        for preset in Preset.allCases {
            XCTAssertEqual(preset.apply(to: solid(0.4)).extent, frame, preset.rawValue)
        }
    }

    func testBrightLightsStayAboveWhite() {
        for preset in Preset.allCases {
            let center = pixel(of: preset.apply(to: solid(3)))
            XCTAssertGreaterThan(center.y, 1.5, "HDR потерян: \(preset.rawValue)")
        }
    }

    /// В комнате пресет не должен делать снимок темнее, чем у обычной камеры.
    func testMidtonesStayBright() {
        for preset in Preset.allCases {
            let center = pixel(of: preset.apply(to: solid(0.2)))
            XCTAssertGreaterThan(center.y, 0.19, "Темнит: \(preset.rawValue)")
        }
    }

    func testPresetsAreDifferent() {
        let results = Preset.allCases.map { pixel(of: $0.apply(to: solid(0.18))) }
        XCTAssertNotEqual(results[0], results[1])
        XCTAssertNotEqual(results[1], results[2])
    }

    func testSkyMatteDarkensOnlySky() {
        let image = solid(0.6)
        let sky = Preset.sun.apply(to: image, skyMatte: solid(1))
        let ground = Preset.sun.apply(to: image, skyMatte: solid(0))
        XCTAssertLessThan(pixel(of: sky).y, pixel(of: ground).y)
    }

    private func solid(_ value: CGFloat) -> CIImage {
        let color = CIColor(red: value, green: value, blue: value, colorSpace: ColorSpaces.working)
        return CIImage(color: color ?? .gray).cropped(to: frame)
    }

    private func pixel(of image: CIImage) -> SIMD4<Float> {
        var value = SIMD4<Float>(repeating: 0)
        context.render(
            image,
            toBitmap: &value,
            rowBytes: MemoryLayout<SIMD4<Float>>.size,
            bounds: CGRect(x: 32, y: 24, width: 1, height: 1),
            format: .RGBAf,
            colorSpace: ColorSpaces.working
        )
        return value
    }
}
