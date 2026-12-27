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

    /// Готовая картинка в центре кадра совпадает с формулой пресета: эффекты не портят цвет.
    func testRenderedColorMatchesLook() {
        let colors: [SIMD3<Float>] = [
            SIMD3(0.1, 0.1, 0.1), SIMD3(0.3, 0.3, 0.3), SIMD3(0.5, 0.5, 0.5), SIMD3(0.8, 0.8, 0.8),
            SIMD3(0.8, 0.6, 0.5), SIMD3(0.4, 0.6, 0.8)
        ]
        for preset in Preset.allCases {
            for color in colors {
                let expected = preset.look.apply(to: color)
                let result = pixel(of: preset.apply(to: solid(color)), in: ColorSpaces.displayP3)
                let name = "\(preset.rawValue) \(color)"
                XCTAssertEqual(result.x, expected.x, accuracy: 0.02, name)
                XCTAssertEqual(result.y, expected.y, accuracy: 0.02, name)
                XCTAssertEqual(result.z, expected.z, accuracy: 0.02, name)
            }
        }
    }

    /// Виньетка только намечена: угол темнее центра, но не проваливается.
    func testCornersStayVisible() {
        for preset in Preset.allCases {
            let image = preset.apply(to: solid(0.2))
            let ratio = pixel(of: image, x: 0, y: 0).y / pixel(of: image).y
            XCTAssertGreaterThan(ratio, 0.78, preset.rawValue)
            XCTAssertLessThan(ratio, 1.02, preset.rawValue)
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

    /// Цвет задан так же, как в Look: Display P3 с обычной гаммой.
    private func solid(_ value: SIMD3<Float>) -> CIImage {
        let color = CIColor(
            red: CGFloat(value.x), green: CGFloat(value.y), blue: CGFloat(value.z),
            colorSpace: ColorSpaces.displayP3
        )
        return CIImage(color: color ?? .gray).cropped(to: frame)
    }

    private func pixel(
        of image: CIImage,
        x: CGFloat = 32,
        y: CGFloat = 24,
        in space: CGColorSpace = ColorSpaces.working
    ) -> SIMD4<Float> {
        var value = SIMD4<Float>(repeating: 0)
        context.render(
            image,
            toBitmap: &value,
            rowBytes: MemoryLayout<SIMD4<Float>>.size,
            bounds: CGRect(x: x, y: y, width: 1, height: 1),
            format: .RGBAf,
            colorSpace: space
        )
        return value
    }
}
