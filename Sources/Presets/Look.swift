import Foundation

/// Цветовой характер пресета: чистая математика без Core Image.
/// Из неё один раз строится таблица цветов, которую затем используют
/// и превью, и фото, и видео.
struct Look {
    /// Сдвиг баланса белого: больше нуля — теплее.
    var warmth: Float = 0
    /// Насколько высветлить тени.
    var shadowLift: Float = 0
    /// Насколько притушить света.
    var highlightRolloff: Float = 0
    /// Сила S-образной кривой, от 0 до 1.
    var contrast: Float = 0
    /// «Плёночный» подъём чёрного.
    var fade: Float = 0
    /// Насыщенность для всех цветов.
    var saturation: Float = 0
    /// Насыщенность в основном для блёклых цветов.
    var vibrance: Float = 0
    var shadowTint = SIMD3<Float>(0, 0, 0)
    var highlightTint = SIMD3<Float>(0, 0, 0)

    static let cubeSize = 33

    func apply(to color: SIMD3<Float>) -> SIMD3<Float> {
        // Чисто-белое не теплеет, иначе облака и блики станут жёлтыми.
        let inputLuma = Look.luma(color)
        let warm = warmth * (1 - inputLuma * inputLuma * inputLuma)
        var c = color * SIMD3<Float>(1 + warm, 1, 1 - warm)

        // Кривая считается по яркости, а не по каналам: так не уплывают оттенки кожи и неба.
        let base = Look.luma(c)
        let toned = tone(base)
        let ratio: Float = base > 0.0001 ? toned / base : 1
        let scaled = c * ratio
        let shifted = c + SIMD3<Float>(repeating: toned - base)
        c = (scaled + shifted) * 0.5
        c = SIMD3<Float>(repeating: fade) + c * (1 - fade)

        let light = Look.luma(c)
        let shadowWeight = (1 - light) * (1 - light)
        let highlightWeight = 4 * light * light * (1 - light)
        c += shadowTint * shadowWeight
        c += highlightTint * highlightWeight

        let gray = Look.luma(c)
        let colorfulness = min(max(c.max() - c.min(), 0), 1)
        let amount = 1 + saturation + vibrance * (1 - colorfulness)
        c = SIMD3<Float>(repeating: gray) + (c - SIMD3<Float>(repeating: gray)) * amount

        return c.clamped(
            lowerBound: SIMD3<Float>(repeating: 0),
            upperBound: SIMD3<Float>(repeating: 1)
        )
    }

    /// Таблица для CIColorCube: RGBA Float32, красный меняется быстрее всех.
    func makeCube() -> Data {
        let size = Look.cubeSize
        let last = Float(size - 1)
        var values: [Float] = []
        values.reserveCapacity(size * size * size * 4)
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size {
                    let input = SIMD3<Float>(Float(red), Float(green), Float(blue)) / last
                    let output = apply(to: input)
                    values.append(output.x)
                    values.append(output.y)
                    values.append(output.z)
                    values.append(1)
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func luma(_ c: SIMD3<Float>) -> Float {
        0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
    }

    private func tone(_ value: Float) -> Float {
        var x = min(max(value, 0), 1)
        let inverse = 1 - x
        let lift = 4 * shadowLift * x * inverse * inverse * inverse
        let rolloff = 4 * highlightRolloff * x * x * x * inverse
        x += lift - rolloff
        let curve = x * x * (3 - 2 * x)
        x += (curve - x) * contrast
        return x
    }
}
