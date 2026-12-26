import CoreImage
import ImageIO
import UIKit

/// Проявляет снимок: накладывает пресет в полном размере и собирает HEIC,
/// в котором рядом с обычной картинкой лежит HDR-версия для ярких экранов.
final class PhotoProcessor: @unchecked Sendable {
    private struct Scene {
        let standard: CIImage
        let highRange: CIImage?
        let skyMatte: CIImage?
        let properties: [String: Any]
    }

    // По одному снимку за раз: кадр 48 Мп занимает сотни мегабайт.
    private let queue = DispatchQueue(label: "kadr.photo-processing", qos: .userInitiated)
    private let context = Rendering.makeContext()

    func develop(_ item: PendingPhotos.Item) async throws -> (data: Data, shot: Shot) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let started = Date()
                let result = Result { try autoreleasepool { try self.render(item) } }
                let seconds = Date().timeIntervalSince(started)
                EventLog.add("Проявка: \(String(format: "%.1f", seconds)) с")
                continuation.resume(with: result)
            }
        }
    }

    private func render(_ item: PendingPhotos.Item) throws -> (data: Data, shot: Shot) {
        let scene = try item.isRAW ? loadRAW(item.url) : loadProcessed(item.url)
        let standard = item.preset.apply(to: scene.standard, skyMatte: scene.skyMatte)
            .settingProperties(cleanMetadata(scene.properties))
        let highRange = scene.highRange.map { item.preset.apply(to: $0, skyMatte: scene.skyMatte) }

        let data = try encode(standard, highRange: highRange)
        let url = try ShotStore.newFileURL(extension: "heic")
        try data.write(to: url)
        return (data, Shot(mode: .photo, url: url, thumbnail: thumbnail(of: standard)))
    }

    // MARK: - Чтение

    /// ProRAW: несколько кадров, уже сведённых камерой, без потери данных в светах и тенях.
    private func loadRAW(_ url: URL) throws -> Scene {
        guard let raw = CIRAWFilter(imageURL: url) else { throw CameraError.processingFailed }
        raw.extendedDynamicRangeAmount = 0
        guard let standard = raw.outputImage else { throw CameraError.processingFailed }
        raw.extendedDynamicRangeAmount = 1
        let highRange = raw.outputImage

        var properties: [String: Any] = [:]
        for (key, value) in raw.properties {
            if let key = key as? String { properties[key] = value }
        }
        let sky = raw.semanticSegmentationSkyMatte.map {
            upright($0, orientation: raw.orientation, like: standard)
        }
        EventLog.add("Маска неба: \(sky == nil ? "нет" : "есть")")
        return Scene(standard: standard, highRange: highRange, skyMatte: sky, properties: properties)
    }

    /// Обычный снимок: система уже свела его сама, HDR хранится в карте яркости.
    private func loadProcessed(_ url: URL) throws -> Scene {
        guard let standard = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            throw CameraError.processingFailed
        }
        let expanded = CIImage(contentsOf: url, options: [
            .applyOrientationProperty: true,
            .expandToHDR: true
        ])
        let highRange = expanded.flatMap { $0.contentHeadroom > 1 ? $0 : nil }
        return Scene(
            standard: standard,
            highRange: highRange,
            skyMatte: nil,
            properties: standard.properties
        )
    }

    /// Маска может прийти в ориентации сенсора, а снимок уже повёрнут.
    private func upright(
        _ matte: CIImage,
        orientation: CGImagePropertyOrientation,
        like image: CIImage
    ) -> CIImage {
        let matteIsWide = matte.extent.width > matte.extent.height
        let imageIsWide = image.extent.width > image.extent.height
        return matteIsWide == imageIsWide ? matte : matte.oriented(orientation)
    }

    // MARK: - Запись

    private func encode(_ standard: CIImage, highRange: CIImage?) throws -> Data {
        let quality = CIImageRepresentationOption(
            rawValue: kCGImageDestinationLossyCompressionQuality as String
        )
        if let highRange {
            let options: [CIImageRepresentationOption: Any] = [quality: 0.92, .hdrImage: highRange]
            // 10 бит на канал: небо остаётся плавным, без ступенек.
            if let data = try? context.heif10Representation(
                of: standard, colorSpace: ColorSpaces.displayP3, options: options
            ), hasHighRange(data) {
                return data
            }
            if let data = context.heifRepresentation(
                of: standard, format: .RGBA8, colorSpace: ColorSpaces.displayP3, options: options
            ), hasHighRange(data) {
                EventLog.add("HDR записан в 8 бит")
                return data
            }
            EventLog.add("HDR-версия не записалась, сохраняю обычную")
        }
        return try context.heif10Representation(
            of: standard,
            colorSpace: ColorSpaces.displayP3,
            options: [quality: 0.92]
        )
    }

    private func hasHighRange(_ data: Data) -> Bool {
        (CIImage(data: data, options: [.expandToHDR: true])?.contentHeadroom ?? 0) > 1
    }

    /// Дата, место и параметры съёмки остаются. Поворот уже применён к пикселям,
    /// а служебные блоки исходного файла к новому не подходят.
    private func cleanMetadata(_ properties: [String: Any]) -> [String: Any] {
        let kept = [
            kCGImagePropertyExifDictionary,
            kCGImagePropertyExifAuxDictionary,
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyTIFFDictionary
        ]
        var result: [String: Any] = [:]
        for key in kept.map({ $0 as String }) {
            result[key] = properties[key]
        }
        result[kCGImagePropertyOrientation as String] = 1
        if var tiff = result[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            result[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return result
    }

    private func thumbnail(of image: CIImage) -> UIImage? {
        let scale = 240 / max(image.extent.width, image.extent.height)
        let small = image.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale),
            highQualityDownsample: true
        )
        let bounds = small.extent.insetBy(dx: 1, dy: 1).integral
        return context.createCGImage(small, from: bounds).map { UIImage(cgImage: $0) }
    }
}
