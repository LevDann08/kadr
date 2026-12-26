import CoreImage
import Foundation

/// Пресет — это готовое решение за пользователя: цвет, экспозиция и частота кадров видео.
enum Preset: String, CaseIterable, Identifiable {
    case cinema
    case sun
    case overcast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cinema: "Кино"
        case .sun: "Солнце"
        case .overcast: "Пасмурно"
        }
    }

    var symbol: String {
        switch self {
        case .cinema: "film"
        case .sun: "sun.max.fill"
        case .overcast: "cloud.fill"
        }
    }

    /// Подсказка простыми словами, когда выбирать пресет.
    var hint: String {
        switch self {
        case .cinema: "Мягкие цвета и глубокие тени, как в фильме"
        case .sun: "Для яркого дня: небо не выгорает, лица не в тени"
        case .overcast: "Для серого дня: теплее, светлее и сочнее"
        }
    }

    /// Поправка к автоматической экспозиции камеры, в ступенях.
    var exposureBias: Float {
        switch self {
        case .cinema: -0.3
        case .sun: -0.5
        case .overcast: 0.3
        }
    }

    /// 24 кадра в секунду дают «киношное» движение.
    var videoFrameRate: Int32 {
        self == .cinema ? 24 : 30
    }

    /// Затемнение к краям кадра: 0 — нет.
    var vignette: CGFloat {
        self == .cinema ? 0.35 : 0
    }

    var look: Look {
        switch self {
        case .cinema:
            Look(
                warmth: 0.02, shadowLift: 0.03, highlightRolloff: 0.2, contrast: 0.4,
                fade: 0.02, saturation: -0.1, vibrance: 0.05,
                shadowTint: SIMD3<Float>(-0.02, 0.01, 0.03),
                highlightTint: SIMD3<Float>(0.03, 0.006, -0.03)
            )
        case .sun:
            Look(
                warmth: 0.015, shadowLift: 0.3, highlightRolloff: 0.16, contrast: 0.1,
                fade: 0, saturation: 0.06, vibrance: 0.16,
                highlightTint: SIMD3<Float>(0.01, 0.003, -0.008)
            )
        case .overcast:
            Look(
                warmth: 0.035, shadowLift: 0.12, highlightRolloff: 0.02, contrast: 0.3,
                fade: 0, saturation: 0.04, vibrance: 0.2,
                highlightTint: SIMD3<Float>(0.012, 0.004, -0.01)
            )
        }
    }
}

// MARK: - Применение к изображению

extension Preset {
    private static let cubes: [Preset: Data] = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, $0.look.makeCube()) }
    )

    /// Единственная точка, где пресет накладывается на картинку.
    /// Превью, фото и видео проходят через неё, поэтому выглядят одинаково.
    func apply(to image: CIImage) -> CIImage {
        guard let cube = Preset.cubes[self] else { return image }
        let graded = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": Look.cubeSize,
            "inputCubeData": cube,
            "inputColorSpace": ColorSpaces.displayP3
        ])
        return addVignette(to: graded, extent: image.extent)
    }

    private func addVignette(to image: CIImage, extent: CGRect) -> CIImage {
        guard vignette > 0 else { return image }
        // Радиусы считаются от размера кадра: на фото и в превью виньетка одинаковая.
        let halfDiagonal = hypot(extent.width, extent.height) / 2
        let edge = 1 - vignette
        let gradient = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: extent.midX, y: extent.midY),
            "inputRadius0": halfDiagonal * 0.45,
            "inputRadius1": halfDiagonal,
            "inputColor0": CIColor(red: 1, green: 1, blue: 1),
            "inputColor1": CIColor(red: edge, green: edge, blue: edge)
        ])?.outputImage
        guard let gradient else { return image }
        return image
            .applyingFilter("CIMultiplyCompositing", parameters: [
                kCIInputBackgroundImageKey: gradient.cropped(to: extent)
            ])
            .cropped(to: extent)
    }
}

enum ColorSpaces {
    static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    static let video = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
}
