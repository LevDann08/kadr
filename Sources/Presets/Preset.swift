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
        case .cinema: 0
        case .sun: -0.5
        case .overcast: 0.3
        }
    }

    /// 24 кадра в секунду дают «киношное» движение.
    var videoFrameRate: Int32 {
        self == .cinema ? 24 : 30
    }

    /// Размытие фона в видео силами самой камеры, с наведением на лица.
    var usesCinematicBlur: Bool {
        self == .cinema
    }

    /// Затемнение к краям кадра: 0 — нет.
    var vignette: Float {
        self == .cinema ? 0.18 : 0
    }

    /// Тёплый ореол вокруг ярких огней, как на киноплёнке.
    var halation: Float {
        self == .cinema ? 0.35 : 0
    }

    /// Локальный контраст. В пасмурную погоду свет плоский, и объёма нужно больше.
    var clarity: Float {
        switch self {
        case .cinema: 0.12
        case .sun: 0.15
        case .overcast: 0.28
        }
    }

    /// Насколько уплотнить небо, если камера его распознала.
    var skyDepth: Float {
        switch self {
        case .cinema: 0.5
        case .sun: 1
        case .overcast: 0.8
        }
    }

    var look: Look {
        switch self {
        case .cinema:
            Look(
                warmth: 0.02, shadowLift: 0.12, highlightRolloff: 0.05, contrast: 0.4,
                fade: 0.015, saturation: -0.06, vibrance: 0.05,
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
    /// Света ярче белого сохраняются, маска неба есть только у готового снимка.
    func apply(to image: CIImage, skyMatte: CIImage? = nil) -> CIImage {
        var scene = image
        if let skyMatte {
            scene = SceneEffects.deepenSky(scene, matte: skyMatte, amount: skyDepth)
        }
        scene = SceneEffects.addClarity(scene, amount: clarity)

        guard let cube = Preset.cubes[self] else { return scene }
        let graded = (SceneEffects.normalized(scene) ?? scene)
            .applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": Look.cubeSize,
                "inputCubeData": cube,
                "inputColorSpace": ColorSpaces.displayP3
            ])
        return SceneEffects.finish(graded, original: scene, halation: halation, vignette: vignette) ?? graded
    }
}
