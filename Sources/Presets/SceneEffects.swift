import CoreImage

/// Эффекты, которые смотрят на сцену, а не просто меняют цвет пикселя.
/// Все размеры заданы долей кадра, поэтому превью и снимок на 48 Мп выглядят одинаково.
enum SceneEffects {
    /// Объём: усиливает разницу участка с окружением, не трогая общий контраст.
    static func addClarity(_ image: CIImage, amount: Float) -> CIImage {
        guard amount > 0 else { return image }
        return run("kadrClarity", on: image, [image, softened(image, radius: 0.02), amount]) ?? image
    }

    /// Плотное небо и облака. Маску неба даёт сама камера.
    static func deepenSky(_ image: CIImage, matte: CIImage, amount: Float) -> CIImage {
        guard amount > 0 else { return image }
        return run("kadrSky", on: image, [image, fit(matte, to: image.extent), amount]) ?? image
    }

    /// Убирает яркость выше белого, чтобы цветовая таблица видела только цвет.
    static func normalized(_ image: CIImage) -> CIImage? {
        run("kadrNormalize", on: image, [image])
    }

    /// Возвращает HDR-света, добавляет плёночный ореол вокруг огней и виньетку.
    static func finish(
        _ graded: CIImage,
        original: CIImage,
        halation: Float,
        vignette: Float
    ) -> CIImage? {
        let extent = original.extent
        var glow = original
        if halation > 0, let lights = run("kadrLights", on: original, [original, lightLimit]) {
            glow = softened(lights, radius: 0.018)
        }
        let halfDiagonal = Float(hypot(extent.width, extent.height) / 2)
        return run("kadrFinish", on: original, [
            graded, original, glow, halation, lightLimit, vignette,
            Float(extent.midX), Float(extent.midY), halfDiagonal
        ])
    }

    /// Предел яркости для ореола. Отдельный аргумент обязателен: у kadrLights и kadrNormalize
    /// один и тот же вход, и без различия в аргументах Core Image подставлял один вместо другого.
    private static let lightLimit: Float = 4

    // MARK: - Вспомогательное

    /// Дешёвое сильное размытие: считается на уменьшенной копии.
    private static func softened(_ image: CIImage, radius: CGFloat) -> CIImage {
        let extent = image.extent
        let longSide = max(extent.width, extent.height)
        let scale = min(1, 512 / longSide)
        return image
            .clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
            .applyingGaussianBlur(sigma: Double(radius * longSide * scale))
            .transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            .cropped(to: extent)
    }

    private static func fit(_ matte: CIImage, to extent: CGRect) -> CIImage {
        let source = matte.extent
        guard source.width > 0, source.height > 0 else { return matte }
        return matte
            .transformed(by: CGAffineTransform(translationX: -source.minX, y: -source.minY))
            .transformed(by: CGAffineTransform(
                scaleX: extent.width / source.width,
                y: extent.height / source.height
            ))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
    }

    private static func run(_ name: String, on image: CIImage, _ arguments: [Any]) -> CIImage? {
        guard let kernel = kernels[name] else { return nil }
        if let color = kernel as? CIColorKernel {
            return color.apply(extent: image.extent, arguments: arguments)
        }
        return kernel.apply(extent: image.extent, roiCallback: { _, rect in rect }, arguments: arguments)
    }

    /// Собираются один раз при первом кадре. Тест проверяет, что код для GPU корректен.
    static let kernels: [String: CIKernel] = {
        guard let list = try? CIKernel.kernels(withMetalString: source) else { return [:] }
        return Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }()

    private static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static inline float kadrLuma(float3 c) {
        return dot(c, float3(0.2290, 0.6917, 0.0793));
    }

    static inline float kadrPeak(float3 c) {
        return max(c.r, max(c.g, c.b));
    }

    static inline float3 kadrLight(float3 c, float limit) {
        return min(c, float3(limit)) * smoothstep(0.85, 1.15, kadrPeak(c));
    }

    [[ stitchable ]] float4 kadrClarity(coreimage::sample_t s, coreimage::sample_t around, float amount) {
        float here = max(kadrLuma(s.rgb), 0.0) + 0.02;
        float near = max(kadrLuma(around.rgb), 0.0) + 0.02;
        float gain = clamp(pow(here / near, amount), 0.75, 1.35);
        return float4(s.rgb * gain, s.a);
    }

    [[ stitchable ]] float4 kadrSky(coreimage::sample_t s, coreimage::sample_t matte, float amount) {
        float m = clamp(matte.r, 0.0, 1.0) * amount;
        float gray = kadrLuma(s.rgb);
        float3 rich = gray + (s.rgb - gray) * (1.0 + 0.25 * m);
        return float4(max(rich, 0.0) * (1.0 - 0.28 * m), s.a);
    }

    [[ stitchable ]] float4 kadrNormalize(coreimage::sample_t s) {
        return float4(s.rgb / max(1.0, kadrPeak(s.rgb)), s.a);
    }

    [[ stitchable ]] float4 kadrLights(coreimage::sample_t s, float limit) {
        return float4(kadrLight(s.rgb, limit), 1.0);
    }

    [[ stitchable ]] float4 kadrFinish(coreimage::sample_t graded, coreimage::sample_t original,
                                       coreimage::sample_t glow, float halation, float limit, float vignette,
                                       float centerX, float centerY, float halfDiagonal,
                                       coreimage::destination dest) {
        float3 c = graded.rgb * max(1.0, kadrPeak(original.rgb));
        float spill = max(kadrLuma(glow.rgb) - kadrLuma(kadrLight(original.rgb, limit)), 0.0);
        c += float3(1.0, 0.40, 0.14) * spill * halation;
        float d = distance(dest.coord(), float2(centerX, centerY)) / halfDiagonal;
        c *= 1.0 - vignette * smoothstep(0.45, 1.0, d);
        return float4(c, graded.a);
    }
    """
}
