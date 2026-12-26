import Foundation
import Photos

/// Временные файлы для просмотра и сохранение в «Фото».
enum ShotStore {
    private static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Shots", isDirectory: true)
    }

    static func newFileURL(extension ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    /// Вызывается при запуске: снимки уже лежат в «Фото», копии больше не нужны.
    static func removeOldFiles() {
        try? FileManager.default.removeItem(at: folder)
    }

    static func save(photo data: Data) async throws {
        try await requestAccess()
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    /// Запасной путь: исходный снимок без пресета.
    static func save(photoAt url: URL) async throws {
        try await requestAccess()
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
        }
    }

    static func save(videoAt url: URL) async throws {
        try await requestAccess()
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
        }
    }

    private static func requestAccess() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw CameraError.libraryDenied
        }
    }
}
