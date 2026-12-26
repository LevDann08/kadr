import AVFoundation

/// Ведёт один снимок от нажатия до готовых данных.
final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let onShutter: () -> Void
    private let onFinish: (Result<Data, Error>) -> Void
    private var data: Data?
    private var failure: Error?

    init(onShutter: @escaping () -> Void, onFinish: @escaping (Result<Data, Error>) -> Void) {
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
        } else {
            data = photo.fileDataRepresentation()
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        if let data {
            onFinish(.success(data))
        } else {
            onFinish(.failure(error ?? failure ?? CameraError.captureFailed))
        }
    }
}
