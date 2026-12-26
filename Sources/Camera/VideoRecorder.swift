import AVFoundation
import CoreImage
import VideoToolbox

/// Записывает уже обработанные кадры и звук в файл.
/// Все методы, кроме finish(), вызываются только с очереди камеры.
final class VideoRecorder: @unchecked Sendable {
    struct Settings {
        let size: CGSize
        let isHDR: Bool
        let rotation: CGFloat
        let frameRate: Int32
        let audio: [String: Any]?
    }

    private let settings: Settings
    private let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let context: CIContext
    private var hasStarted = false
    private var droppedFrames = 0

    init(settings: Settings, context: CIContext) throws {
        self.settings = settings
        self.context = context
        url = try ShotStore.newFileURL(extension: "mov")
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: VideoRecorder.videoSettings(for: settings)
        )
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = CGAffineTransform(rotationAngle: settings.rotation)

        let pixelFormat = settings.isHDR
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_32BGRA
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                kCVPixelBufferWidthKey as String: Int(settings.size.width),
                kCVPixelBufferHeightKey as String: Int(settings.size.height),
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
        )

        if let audio = settings.audio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audio)
            input.expectsMediaDataInRealTime = true
            audioInput = input
        } else {
            audioInput = nil
        }

        guard writer.canAdd(videoInput) else { throw CameraError.recordingFailed }
        writer.add(videoInput)
        if let audioInput {
            guard writer.canAdd(audioInput) else { throw CameraError.recordingFailed }
            writer.add(audioInput)
        }
        guard writer.startWriting() else { throw writer.error ?? CameraError.recordingFailed }
    }

    private static func videoSettings(for settings: Settings) -> [String: Any] {
        // Около 0,2 бита на пиксель: 4K при 30 кадрах — примерно 50 Мбит/с, как у системной камеры.
        let pixels = settings.size.width * settings.size.height
        let bitRate = Int(pixels * CGFloat(settings.frameRate) * 0.2)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoExpectedSourceFrameRateKey: Int(settings.frameRate)
        ]
        let color: [String: Any]
        if settings.isHDR {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            color = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
        } else {
            color = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        }
        return [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(settings.size.width),
            AVVideoHeightKey: Int(settings.size.height),
            AVVideoColorPropertiesKey: color,
            AVVideoCompressionPropertiesKey: compression
        ]
    }

    func appendVideo(_ image: CIImage, at time: CMTime) {
        guard writer.status == .writing, image.extent.size == settings.size else { return }
        if !hasStarted {
            writer.startSession(atSourceTime: time)
            hasStarted = true
        }
        guard videoInput.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else {
            droppedFrames += 1
            return
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else {
            droppedFrames += 1
            return
        }
        if settings.isHDR { markAsHDR(buffer) }
        context.render(
            image,
            to: buffer,
            bounds: image.extent,
            colorSpace: settings.isHDR ? ColorSpaces.videoHDR : ColorSpaces.videoSDR
        )
        adaptor.append(buffer, withPresentationTime: time)
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        // Звук до первого кадра отбрасывается, чтобы видео не начиналось с чёрного экрана.
        guard hasStarted, writer.status == .writing,
              let audioInput, audioInput.isReadyForMoreMediaData else { return }
        audioInput.append(sample)
    }

    func finish() async throws -> URL {
        guard hasStarted, writer.status == .writing else {
            let error = writer.error
            writer.cancelWriting()
            throw error ?? CameraError.recordingFailed
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        await writer.finishWriting()
        EventLog.add("Видео \(Int(settings.size.width))×\(Int(settings.size.height)), HDR: \(settings.isHDR ? "да" : "нет"), пропущено кадров: \(droppedFrames)")
        guard writer.status == .completed else {
            throw writer.error ?? CameraError.recordingFailed
        }
        return url
    }

    /// Core Image переводит цвет в YCbCr по этим меткам, а кодек пишет их в файл.
    private func markAsHDR(_ buffer: CVPixelBuffer) {
        let marks: [(CFString, CFString)] = [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020)
        ]
        for (key, value) in marks {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
    }
}
