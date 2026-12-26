import AVFoundation
import CoreImage

/// Записывает уже обработанные кадры и звук в файл.
/// Все методы, кроме finish(), вызываются только с очереди камеры.
final class VideoRecorder: @unchecked Sendable {
    private let url: URL
    private let size: CGSize
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let context: CIContext
    private var hasStarted = false

    init(
        size: CGSize,
        rotation: CGFloat,
        frameRate: Int32,
        audioSettings: [String: Any]?,
        context: CIContext
    ) throws {
        self.size = size
        self.context = context
        url = try ShotStore.newFileURL(extension: "mov")
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 16_000_000,
                AVVideoExpectedSourceFrameRateKey: Int(frameRate)
            ]
        ])
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = CGAffineTransform(rotationAngle: rotation)

        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
        )

        if let audioSettings {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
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

    func appendVideo(_ image: CIImage, at time: CMTime) {
        guard writer.status == .writing, image.extent.size == size else { return }
        if !hasStarted {
            writer.startSession(atSourceTime: time)
            hasStarted = true
        }
        guard videoInput.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        context.render(image, to: buffer, bounds: image.extent, colorSpace: ColorSpaces.video)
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
        guard writer.status == .completed else {
            throw writer.error ?? CameraError.recordingFailed
        }
        return url
    }
}
