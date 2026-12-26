import AVFoundation

/// Выбор камеры и её режима. Всё определяется по факту на устройстве, без догадок о модели.
enum CaptureFormats {
    struct Video {
        let device: AVCaptureDevice
        let format: AVCaptureDevice.Format
        let isHDR: Bool
        let isCinematic: Bool
    }

    static func camera(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        // Тройная камера сама переключает объективы при зуме; остальные — запасные варианты.
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInWideAngleCamera, .builtInTrueDepthCamera, .builtInUltraWideCamera]
        return types.lazy
            .compactMap { AVCaptureDevice.default($0, for: .video, position: position) }
            .first
    }

    /// Лучший режим 4K. Сначала с размытием фона, если пресет его просит, затем обычный.
    static func video(_ position: AVCaptureDevice.Position, preset: Preset) -> Video? {
        if preset.usesCinematicBlur, let cinematic = cinematicVideo(position) {
            return cinematic
        }
        guard let device = camera(position) else { return nil }
        let rate = Double(preset.videoFrameRate)
        return best(of: device, isCinematic: false) { format in
            format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= rate && rate <= $0.maxFrameRate
            }
        }
    }

    /// Размытие умеют только сдвоенная камера сзади и TrueDepth спереди.
    private static func cinematicVideo(_ position: AVCaptureDevice.Position) -> Video? {
        let type: AVCaptureDevice.DeviceType = position == .back ? .builtInDualWideCamera : .builtInTrueDepthCamera
        guard let device = AVCaptureDevice.default(type, for: .video, position: position) else { return nil }
        return best(of: device, isCinematic: true) { $0.isCinematicVideoCaptureSupported }
    }

    private static func best(
        of device: AVCaptureDevice,
        isCinematic: Bool,
        where isSuitable: (AVCaptureDevice.Format) -> Bool
    ) -> Video? {
        let formats = device.formats.filter { format in
            let size = format.formatDescription.dimensions
            return size.width == 3840 && size.height == 2160 && isSuitable(format)
        }
        // Чем ниже предельная частота, тем меньше сенсор жертвует качеством ради скорости.
        func speed(_ format: AVCaptureDevice.Format) -> Double {
            format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        }
        if let format = formats.filter(isHDR).min(by: { speed($0) < speed($1) }) {
            return Video(device: device, format: format, isHDR: true, isCinematic: isCinematic)
        }
        if let format = formats.filter(isSDR).min(by: { speed($0) < speed($1) }) {
            return Video(device: device, format: format, isHDR: false, isCinematic: isCinematic)
        }
        return nil
    }

    static func isHDR(_ format: AVCaptureDevice.Format) -> Bool {
        format.formatDescription.mediaSubType.rawValue == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            && format.supportedColorSpaces.contains(.HLG_BT2020)
    }

    private static func isSDR(_ format: AVCaptureDevice.Format) -> Bool {
        format.formatDescription.mediaSubType.rawValue == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }

    // MARK: - Размер снимка

    static func area(_ size: CMVideoDimensions) -> Int {
        Int(size.width) * Int(size.height)
    }

    /// Самый большой размер, который камера отдаёт сразу. Промежуточные 18 и 24 Мп
    /// система умеет собирать только позже и сама, пресет на них не наложить.
    static func fullPhotoSize(of format: AVCaptureDevice.Format) -> CMVideoDimensions? {
        format.supportedMaxPhotoDimensions
            .filter { area($0) <= 13_000_000 || area($0) >= 40_000_000 }
            .max { area($0) < area($1) }
    }

    /// 12 Мп: пиксели сенсора объединяются и собирают больше света.
    static func brightPhotoSize(of format: AVCaptureDevice.Format) -> CMVideoDimensions? {
        format.supportedMaxPhotoDimensions
            .filter { area($0) <= 13_000_000 }
            .max { area($0) < area($1) }
    }
}
