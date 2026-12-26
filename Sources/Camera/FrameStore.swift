import CoreImage
import Foundation

/// Последний кадр для превью. Пишет очередь камеры, читает главный поток.
final class FrameStore: @unchecked Sendable {
    struct Frame {
        let image: CIImage
        let isMirrored: Bool
    }

    private let lock = NSLock()
    private var latest: Frame?

    func put(_ frame: Frame) {
        lock.lock()
        latest = frame
        lock.unlock()
    }

    /// Отдаёт кадр один раз, чтобы не рисовать одно и то же повторно.
    func take() -> Frame? {
        lock.lock()
        defer { lock.unlock() }
        let frame = latest
        latest = nil
        return frame
    }
}
