import AVFoundation
import UIKit

enum CaptureMode: String, CaseIterable, Identifiable {
    case photo
    case video

    var id: String { rawValue }
    var title: String { self == .photo ? "Фото" : "Видео" }
    /// Ширина к высоте кадра в портретной ориентации.
    var aspectRatio: CGFloat { self == .photo ? 3.0 / 4.0 : 9.0 / 16.0 }
}

enum CameraError: LocalizedError {
    case noCamera
    case cannotConfigure
    case notReady
    case captureFailed
    case processingFailed
    case recordingFailed
    case libraryDenied

    var errorDescription: String? {
        switch self {
        case .noCamera: "Камера не найдена"
        case .cannotConfigure: "Не удалось настроить камеру"
        case .notReady: "Камера ещё не готова, попробуйте снова"
        case .captureFailed: "Не удалось сделать снимок"
        case .processingFailed: "Не удалось обработать снимок"
        case .recordingFailed: "Не удалось записать видео"
        case .libraryDenied: "Нет доступа к «Фото», поэтому снимок не сохранён"
        }
    }
}

struct ZoomOption: Identifiable, Equatable {
    /// Значение videoZoomFactor для камеры.
    let factor: CGFloat
    /// Привычное значение для человека: 0,5×, 1×, 2×, 4×.
    let display: CGFloat

    var id: CGFloat { factor }
}

/// Что интерфейсу нужно знать о текущей камере.
struct CameraInfo {
    var zoomOptions: [ZoomOption] = []
    var zoom: CGFloat = 1
    /// videoZoomFactor, который соответствует привычному 1×.
    var baseZoom: CGFloat = 1
}

struct RawPhoto {
    let data: Data
    let preset: Preset
}

struct Shot: Identifiable {
    let id = UUID()
    let mode: CaptureMode
    let url: URL
    let thumbnail: UIImage?
}
