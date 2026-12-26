import AVFoundation

/// Ведёт один снимок от нажатия до готовых данных.
final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    struct Output {
        let data: Data
        let isRAW: Bool
    }

    private let onShutter: () -> Void
    private let onFinish: (Result<Output, Error>) -> Void
    private var output: Output?
    private var failure: Error?

    init(onShutter: @escaping () -> Void, onFinish: @escaping (Result<Output, Error>) -> Void) {
        self.onShutter = onShutter
        self.onFinish = onFinish
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings
    ) {
        onShutter()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            failure = error
            return
        }
        let size = photo.isRawPhoto
            ? photo.resolvedSettings.rawPhotoDimensions
            : photo.resolvedSettings.photoDimensions
        EventLog.add("Снимок \(size.width)×\(size.height), ProRAW: \(photo.isRawPhoto ? "да" : "нет")")
        if let data = photo.fileDataRepresentation() {
            self.output = Output(data: data, isRAW: photo.isRawPhoto)
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        if let result = self.output {
            onFinish(.success(result))
        } else {
            onFinish(.failure(error ?? failure ?? CameraError.captureFailed))
        }
    }
}
