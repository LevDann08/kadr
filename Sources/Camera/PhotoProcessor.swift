import CoreImage
import ImageIO
import UIKit

/// Накладывает пресет на снимок в полном размере и собирает готовый HEIC.
final class PhotoProcessor: @unchecked Sendable {
    // Снимки обрабатываются по одному, чтобы серия кадров не заняла всю память.
    private let queue = DispatchQueue(label: "kadr.photo-processing", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])

    func process(_ raw: RawPhoto) async throws -> (data: Data, shot: Shot) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let result = Result { try autoreleasepool { try self.render(raw) } }
                continuation.resume(with: result)
            }
        }
    }

    private func render(_ raw: RawPhoto) throws -> (data: Data, shot: Shot) {
        guard let source = CIImage(data: raw.data, options: [.applyOrientationProperty: true]) else {
            throw CameraError.processingFailed
        }
        let styled = raw.preset.apply(to: source)
            .settingProperties(cleanMetadata(source.properties))

        let quality = CIImageRepresentationOption(
            rawValue: kCGImageDestinationLossyCompressionQuality as String
        )
        guard let data = context.heifRepresentation(
            of: styled,
            format: .RGBA8,
            colorSpace: ColorSpaces.displayP3,
            options: [quality: 0.9]
        ) else {
            throw CameraError.processingFailed
        }

        let url = try ShotStore.newFileURL(extension: "heic")
        try data.write(to: url)
        let shot = Shot(mode: .photo, url: url, thumbnail: thumbnail(of: styled))
        return (data, shot)
    }

    /// Дата, объектив и прочие данные съёмки остаются. Поворот уже применён к пикселям,
    /// а служебный блок Apple описывает исходный файл и к новому не подходит.
    private func cleanMetadata(_ properties: [String: Any]) -> [String: Any] {
        var result = properties
        result[kCGImagePropertyOrientation as String] = 1
        result[kCGImagePropertyMakerAppleDictionary as String] = nil
        if var tiff = result[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            result[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return result
    }

    private func thumbnail(of image: CIImage) -> UIImage? {
        let scale = 240 / max(image.extent.width, image.extent.height)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(small, from: small.extent.integral) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
