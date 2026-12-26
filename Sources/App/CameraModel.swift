import AVFoundation
import Observation
import UIKit

/// Состояние экрана камеры и действия пользователя.
@MainActor
@Observable
final class CameraModel {
    enum Status: Equatable {
        case starting
        case ready
        case denied
        case failed(String)
    }

    struct Message: Identifiable, Equatable {
        let id = UUID()
        let text: String
        var offersSettings = false
    }

    private(set) var status = Status.starting
    private(set) var mode = CaptureMode.photo
    private(set) var preset: Preset
    private(set) var zoomOptions: [ZoomOption] = []
    private(set) var zoom: CGFloat = 1
    private(set) var baseZoom: CGFloat = 1
    private(set) var zoomLimits: ClosedRange<CGFloat> = 1...1
    private(set) var recordingStart: Date?
    private(set) var lastShot: Shot?
    /// Растёт с каждым снимком: по нему экран «моргает».
    private(set) var shutterCount = 0
    /// Камера перестраивается, кнопки ждут.
    private(set) var isBusy = false
    /// Снимок проявляется: накладывается пресет, собирается HDR.
    private(set) var isDeveloping = false
    private var capturesInFlight = 0
    var message: Message?

    var isRecording: Bool { recordingStart != nil }
    var canShoot: Bool { status == .ready && !isBusy && capturesInFlight < 3 }
    private var canReconfigure: Bool {
        status == .ready && !isBusy && !isRecording && capturesInFlight == 0
    }
    var frames: FrameStore { camera.frames }

    @ObservationIgnored private let camera = CameraService()
    @ObservationIgnored private let processor = PhotoProcessor()
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var hasWarnedAboutLens = false
    private static let presetKey = "preset"

    init() {
        let saved = UserDefaults.standard.string(forKey: CameraModel.presetKey)
        preset = saved.flatMap(Preset.init(rawValue:)) ?? .cinema
    }

    // MARK: - Запуск

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        if CrashGuard.install() {
            camera.isSafeMode = true
            message = Message(text: "В прошлый раз камера дала сбой, поэтому сейчас включён простой режим")
        }
        ShotStore.removeOldFiles()

        guard await AVCaptureDevice.requestAccess(for: .video) else {
            status = .denied
            return
        }
        camera.onLensSmudged = { [weak self] in
            Task { @MainActor in self?.warnAboutLens() }
        }
        do {
            CrashGuard.enter()
            apply(try await camera.start(preset: preset))
            status = .ready
            // Метка держится, пока не пройдут первые кадры с эффектами.
            try? await Task.sleep(for: .seconds(2))
            CrashGuard.leave()
            await developPending()
        } catch {
            CrashGuard.leave()
            EventLog.add("Камера не запустилась: \(error)")
            status = .failed(error.localizedDescription)
        }
    }

    func appBecameActive() {
        camera.resume()
        // В фоне графический процессор недоступен, поэтому снимки могли дождаться возвращения.
        if status == .ready {
            Task { await developPending() }
        }
    }

    private func warnAboutLens() {
        guard !hasWarnedAboutLens else { return }
        hasWarnedAboutLens = true
        message = Message(text: "Похоже, объектив испачкан. Протрите его, и снимки станут чётче")
    }

    func appWentToBackground() {
        if isRecording {
            Task { await stopRecording() }
        }
    }

    /// Следит за звонками, другими приложениями и сбоями камеры, пока открыт экран.
    func watchInterruptions() async {
        let center = NotificationCenter.default
        for await _ in center.notifications(named: AVCaptureSession.wasInterruptedNotification) {
            if isRecording { await stopRecording() }
        }
    }

    func watchRuntimeErrors() async {
        let center = NotificationCenter.default
        for await _ in center.notifications(named: AVCaptureSession.runtimeErrorNotification) {
            if isRecording { await stopRecording() }
            camera.resume()
        }
    }

    func watchSubjectChanges() async {
        let center = NotificationCenter.default
        for await _ in center.notifications(named: AVCaptureDevice.subjectAreaDidChangeNotification) {
            camera.resetFocus()
        }
    }

    // MARK: - Настройки съёмки

    func select(_ newPreset: Preset) async {
        // Снятые кадры помнят свой пресет, поэтому в фото его можно менять, не дожидаясь их.
        let isAllowed = mode == .photo ? status == .ready && !isBusy : canReconfigure
        guard newPreset != preset, isAllowed else { return }
        let previous = preset
        preset = newPreset
        isBusy = true
        defer { isBusy = false }
        do {
            apply(try await watched { try await camera.select(newPreset) })
            UserDefaults.standard.set(newPreset.rawValue, forKey: CameraModel.presetKey)
        } catch {
            preset = previous
            show(error)
        }
    }

    func select(_ newMode: CaptureMode) async {
        guard newMode != mode, canReconfigure else { return }
        isBusy = true
        defer { isBusy = false }

        var hasMicrophone = false
        if newMode == .video {
            hasMicrophone = await AVCaptureDevice.requestAccess(for: .audio)
            if !hasMicrophone {
                message = Message(text: "Нет доступа к микрофону, видео будет без звука", offersSettings: true)
            }
        }
        do {
            let info = try await watched { try await camera.setMode(newMode, withAudio: hasMicrophone) }
            mode = newMode
            apply(info)
        } catch {
            show(error)
        }
    }

    func flipCamera() async {
        guard canReconfigure else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            apply(try await watched { try await camera.flipCamera() })
        } catch {
            show(error)
        }
    }

    func setZoom(_ factor: CGFloat, animated: Bool) {
        zoom = min(max(factor, zoomLimits.lowerBound), zoomLimits.upperBound)
        camera.setZoom(zoom, animated: animated)
    }

    func focus(at point: CGPoint) {
        camera.focus(at: point)
    }

    // MARK: - Спуск

    func shutter() async {
        switch mode {
        case .photo:
            await takePhoto()
        case .video:
            if isRecording {
                await stopRecording()
            } else {
                await startRecording()
            }
        }
    }

    private func takePhoto() async {
        guard canShoot else { return }
        capturesInFlight += 1
        let background = UIApplication.shared.beginBackgroundTask()
        do {
            let raw = try await watched {
                try await camera.capturePhoto {
                    Task { @MainActor in self.shutterCount += 1 }
                }
            }
            try await Task.detached { try PendingPhotos.add(raw) }.value
            capturesInFlight -= 1
        } catch {
            capturesInFlight -= 1
            show(error)
        }
        UIApplication.shared.endBackgroundTask(background)
        await developPending()
    }

    /// Проявляет и сохраняет снимки по очереди, начиная со старых.
    private func developPending() async {
        guard !isDeveloping else { return }
        isDeveloping = true
        let background = UIApplication.shared.beginBackgroundTask()
        defer {
            isDeveloping = false
            UIApplication.shared.endBackgroundTask(background)
        }
        while let item = PendingPhotos.oldest() {
            do {
                let result = try await processor.develop(item)
                lastShot = result.shot
                try await ShotStore.save(photo: result.data)
                PendingPhotos.remove(item)
            } catch CameraError.libraryDenied {
                show(CameraError.libraryDenied)
                return
            } catch {
                EventLog.add("Проявка не удалась: \(error)")
                // Приложение свернули: снимок остаётся на диске и проявится при возвращении.
                guard UIApplication.shared.applicationState == .active else { return }
                guard await saveUnprocessed(item) else { return }
            }
        }
    }

    private func saveUnprocessed(_ item: PendingPhotos.Item) async -> Bool {
        do {
            try await ShotStore.save(photoAt: item.url)
            PendingPhotos.remove(item)
            message = Message(text: "Пресет не применился, сохранён исходный снимок")
            return true
        } catch {
            show(error)
            return false
        }
    }

    private func startRecording() async {
        guard canShoot else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await watched { try await camera.startRecording() }
            recordingStart = Date()
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            show(error)
        }
    }

    private func stopRecording() async {
        guard isRecording else { return }
        recordingStart = nil
        isBusy = true
        UIApplication.shared.isIdleTimerDisabled = false
        // Если приложение свернули, система даст время дописать файл.
        let background = UIApplication.shared.beginBackgroundTask()
        defer {
            isBusy = false
            UIApplication.shared.endBackgroundTask(background)
        }
        do {
            let url = try await camera.stopRecording()
            lastShot = Shot(mode: .video, url: url, thumbnail: await videoThumbnail(url))
            try await ShotStore.save(videoAt: url)
        } catch {
            show(error)
        }
    }

    private func videoThumbnail(_ url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        guard let frame = try? await generator.image(at: .zero) else { return nil }
        return UIImage(cgImage: frame.image)
    }

    /// Если приложение упадёт внутри work, следующий запуск об этом узнает.
    private func watched<T>(_ work: () async throws -> T) async throws -> T {
        CrashGuard.enter()
        defer { CrashGuard.leave() }
        return try await work()
    }

    private func apply(_ info: CameraInfo) {
        zoomOptions = info.zoomOptions
        zoom = info.zoom
        baseZoom = info.baseZoom
        zoomLimits = info.zoomLimits
    }

    private func show(_ error: Error) {
        EventLog.add("Ошибка: \(error)")
        var isLibraryDenied = false
        if case CameraError.libraryDenied = error { isLibraryDenied = true }
        message = Message(text: error.localizedDescription, offersSettings: isLibraryDenied)
    }
}
