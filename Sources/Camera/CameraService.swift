import AVFoundation
import CoreImage

/// Вся работа с AVFoundation. Настройки сессии меняются на sessionQueue,
/// кадры и запись видео обрабатываются на mediaQueue.
final class CameraService: NSObject, @unchecked Sendable {
    /// Что сейчас нужно пользователю. По этому описанию сессия собирается целиком.
    fileprivate struct Plan {
        var position: AVCaptureDevice.Position = .back
        var mode: CaptureMode = .photo
        var preset: Preset = .cinema
        var wantsAudio = false
    }

    let frames = FrameStore()
    /// Простой режим после сбоя: без ProRAW, 4K HDR, киноразмытия и проверки объектива.
    /// Задаётся до start().
    var isSafeMode = false
    /// Вызывается, когда камера заметила грязный объектив.
    var onLensSmudged: (() -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "kadr.session")
    private let mediaQueue = DispatchQueue(label: "kadr.media", qos: .userInteractive)

    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    // Только на sessionQueue.
    private var plan = Plan()
    private var photoOutput: AVCapturePhotoOutput?
    private var device: AVCaptureDevice?
    private var cameraInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var smudgeObservation: NSKeyValueObservation?
    private var isCinematic = false
    private var isHDRVideo = false
    /// Зум в привычных значениях: 1 — основная камера.
    private var displayZoom: CGFloat = 1
    private var photoDelegates: [Int64: PhotoCaptureDelegate] = [:]

    // Только на mediaQueue.
    private var livePreset: Preset = .cinema
    private var isMirrored = false
    private var frameSize = CGSize.zero
    private var recorder: VideoRecorder?
    private let recordingContext = Rendering.makeContext()

    // MARK: - Управление

    func start(preset: Preset) async throws -> CameraInfo {
        try await onSession {
            let modeName = self.isSafeMode ? "простой" : "полный"
            EventLog.add("Эффекты GPU: \(SceneEffects.kernels.count) из 5, режим: \(modeName)")
            self.plan.preset = preset
            try self.rebuild()
            self.session.startRunning()
            return self.info()
        }
    }

    /// Возобновляет работу после звонка, сворачивания или сбоя.
    func resume() {
        sessionQueue.async {
            guard self.device != nil, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    func select(_ preset: Preset) async throws -> CameraInfo {
        try await change { $0.preset = preset }
    }

    func setMode(_ mode: CaptureMode, withAudio: Bool) async throws -> CameraInfo {
        try await change {
            $0.mode = mode
            $0.wantsAudio = withAudio
        }
    }

    func flipCamera() async throws -> CameraInfo {
        try await change { $0.position = $0.position == .back ? .front : .back }
    }

    func setZoom(_ factor: CGFloat, animated: Bool) {
        sessionQueue.async {
            guard let device = self.device else { return }
            let target = self.clampedZoom(factor, for: device)
            self.displayZoom = target / CameraService.baseZoom(of: device)
            self.configure(device) {
                if animated {
                    device.ramp(toVideoZoomFactor: target, withRate: 8)
                } else {
                    device.videoZoomFactor = target
                }
            }
        }
    }

    /// Точка в координатах превью: от (0, 0) слева сверху до (1, 1) справа снизу.
    func focus(at point: CGPoint) {
        sessionQueue.async {
            guard let device = self.device else { return }
            // Превью повёрнуто на 90° относительно сенсора, а у фронтальной ещё и отражено.
            let isFront = self.plan.position == .front
            let target = CGPoint(x: point.y, y: isFront ? point.x : 1 - point.x)
            self.aim(device, at: target)
        }
    }

    func resetFocus() {
        sessionQueue.async {
            // В режиме киноразмытия камера сама следит за главным героем кадра.
            guard let device = self.device, !self.isCinematic else { return }
            self.aim(device, at: CGPoint(x: 0.5, y: 0.5))
        }
    }

    // MARK: - Съёмка

    func capturePhoto(onShutter: @escaping () -> Void) async throws -> RawPhoto {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                guard self.session.isRunning, let device = self.device, let output = self.photoOutput,
                      let connection = output.connection(with: .video),
                      connection.isEnabled, connection.isActive else {
                    continuation.resume(throwing: CameraError.notReady)
                    return
                }
                self.setRotation(self.captureAngle, on: connection)

                let preset = self.plan.preset
                let settings = self.makePhotoSettings(output, isFullSize: self.hasPlentyOfLight(device))
                let id = settings.uniqueID
                let delegate = PhotoCaptureDelegate(onShutter: onShutter) { result in
                    continuation.resume(with: result.map {
                        RawPhoto(data: $0.data, isRAW: $0.isRAW, preset: preset)
                    })
                    self.sessionQueue.async { self.photoDelegates[id] = nil }
                }
                self.photoDelegates[id] = delegate
                output.capturePhoto(with: settings, delegate: delegate)
            }
        }
    }

    func startRecording() async throws {
        let request = try await onSession {
            guard self.session.isRunning else { throw CameraError.notReady }
            let audio = self.audioInput == nil
                ? nil
                : self.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
            // Кадры уже повёрнуты в портрет; здесь остаётся учесть, как держат телефон.
            let rotation = (self.captureAngle - CameraService.portraitAngle) * .pi / 180
            let rate = self.plan.preset.videoFrameRate
            return (rotation: rotation, frameRate: rate, isHDR: self.isHDRVideo, audio: audio)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            mediaQueue.async {
                let result: Result<Void, Error> = Result {
                    guard self.recorder == nil, self.frameSize != .zero else {
                        throw CameraError.notReady
                    }
                    let settings = VideoRecorder.Settings(
                        size: self.frameSize,
                        isHDR: request.isHDR,
                        rotation: request.rotation,
                        frameRate: request.frameRate,
                        audio: request.audio
                    )
                    self.recorder = try VideoRecorder(settings: settings, context: self.recordingContext)
                }
                continuation.resume(with: result)
            }
        }
    }

    func stopRecording() async throws -> URL {
        let finished: VideoRecorder? = await withCheckedContinuation { continuation in
            mediaQueue.async {
                let recorder = self.recorder
                self.recorder = nil
                continuation.resume(returning: recorder)
            }
        }
        guard let finished else { throw CameraError.recordingFailed }
        return try await finished.finish()
    }
}

// MARK: - Кадры и звук

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate,
                         AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === audioOutput {
            recorder?.appendAudio(sampleBuffer)
            return
        }
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let source = CIImage(cvPixelBuffer: pixels)
        frameSize = source.extent.size

        let preview = livePreset.apply(to: CameraService.previewSized(source))
        frames.put(FrameStore.Frame(image: preview, isMirrored: isMirrored))
        if let recorder {
            recorder.appendVideo(
                livePreset.apply(to: source),
                at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            )
        }
    }

    /// Экрану не нужны все пиксели 4K: превью считается на уменьшенном кадре и не греет телефон.
    private static func previewSized(_ image: CIImage) -> CIImage {
        let longSide = max(image.extent.width, image.extent.height)
        guard longSide > 2000 else { return image }
        let scale = 1920 / longSide
        let small = image.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale),
            highQualityDownsample: true
        )
        return small.cropped(to: small.extent.insetBy(dx: 1, dy: 1).integral)
    }
}

// MARK: - Сборка сессии (только на sessionQueue)

private extension CameraService {
    static let portraitAngle: CGFloat = 90

    /// Угол, при котором горизонт в готовом кадре будет ровным.
    var captureAngle: CGFloat {
        rotation?.videoRotationAngleForHorizonLevelCapture ?? CameraService.portraitAngle
    }

    func onSession<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                continuation.resume(with: Result(catching: work))
            }
        }
    }

    /// Меняет план и пересобирает камеру. Если не вышло, возвращает прежнее состояние.
    func change(_ edit: @escaping (inout Plan) -> Void) async throws -> CameraInfo {
        try await onSession {
            let previous = self.plan
            edit(&self.plan)
            let onlyPresetChanged = previous.mode == .photo && self.plan.mode == .photo
                && previous.position == self.plan.position
            if onlyPresetChanged {
                // Для фото пресету хватает новой экспозиции, картинка не прерывается.
                self.applyLivePreset()
                self.applyDeviceSettings()
                return self.info()
            }
            do {
                try self.rebuild()
            } catch {
                self.plan = previous
                try? self.rebuild()
                throw error
            }
            return self.info()
        }
    }

    func rebuild() throws {
        let video = plan.mode == .video && !isSafeMode ? CaptureFormats.video(plan.position, preset: plan.preset) : nil
        guard let newDevice = video?.device ?? CaptureFormats.camera(plan.position) else {
            throw CameraError.noCamera
        }

        session.beginConfiguration()
        do {
            turnOffFormatFeatures()
            removePhotoOutput()
            try installCamera(newDevice)
            try addVideoOutput()
            if let video {
                try configureVideo(video)
            } else {
                configureStandardFormat()
            }
            updateAudio(isOn: plan.mode == .video && plan.wantsAudio)
            configureConnections()
        } catch {
            session.commitConfiguration()
            throw error
        }
        session.commitConfiguration()

        // Возможности снимка зависят от режима камеры, а он окончательно известен только сейчас.
        if plan.mode == .photo {
            try addPhotoOutput(for: newDevice)
            preparePhotoOutput()
        }
        applyLivePreset()
        applyDeviceSettings()

        let isFront = plan.position == .front
        mediaQueue.async {
            self.isMirrored = isFront
            self.frameSize = .zero
        }
        logState(newDevice)
    }

    func applyLivePreset() {
        let preset = plan.preset
        mediaQueue.async { self.livePreset = preset }
    }

    /// Эти функции привязаны к текущему режиму камеры: их надо выключить до его смены.
    func turnOffFormatFeatures() {
        if let cameraInput, cameraInput.isCinematicVideoCaptureEnabled {
            cameraInput.isCinematicVideoCaptureEnabled = false
        }
        if let device, device.isCameraLensSmudgeDetectionEnabled {
            configure(device) {
                device.setCameraLensSmudgeDetectionEnabled(false, detectionInterval: .invalid)
            }
        }
        isCinematic = false
        isHDRVideo = false
    }

    func installCamera(_ newDevice: AVCaptureDevice) throws {
        guard newDevice.uniqueID != device?.uniqueID else { return }
        let newInput = try AVCaptureDeviceInput(device: newDevice)
        let oldInput = cameraInput
        if let oldInput { session.removeInput(oldInput) }
        guard session.canAddInput(newInput) else {
            if let oldInput { session.addInput(oldInput) }
            throw CameraError.cannotConfigure
        }
        session.addInput(newInput)
        cameraInput = newInput
        device = newDevice
        rotation = AVCaptureDevice.RotationCoordinator(device: newDevice, previewLayer: nil)
        smudgeObservation = newDevice.observe(\.cameraLensSmudgeDetectionStatus, options: [.new]) {
            [weak self] device, _ in
            if device.cameraLensSmudgeDetectionStatus == .smudged { self?.onLensSmudged?() }
        }
    }

    func addVideoOutput() throws {
        guard !session.outputs.contains(videoOutput) else { return }
        guard session.canAddOutput(videoOutput) else { throw CameraError.cannotConfigure }
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: mediaQueue)
        audioOutput.setSampleBufferDelegate(self, queue: mediaQueue)
        session.addOutput(videoOutput)
    }

    // MARK: Фото

    func configureStandardFormat() {
        session.automaticallyConfiguresCaptureDeviceForWideColor = true
        let wanted: AVCaptureSession.Preset = plan.mode == .photo ? .photo : .hd1920x1080
        session.sessionPreset = session.canSetSessionPreset(wanted) ? wanted : .high
        setPixelFormat(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
    }

    func removePhotoOutput() {
        if let photoOutput { session.removeOutput(photoOutput) }
        photoOutput = nil
    }

    func addPhotoOutput(for device: AVCaptureDevice) throws {
        let output = AVCapturePhotoOutput()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddOutput(output) else { throw CameraError.cannotConfigure }
        session.addOutput(output)

        output.maxPhotoQualityPrioritization = .quality
        if let size = CaptureFormats.fullPhotoSize(of: device.activeFormat) {
            output.maxPhotoDimensions = size
        }
        output.isAppleProRAWEnabled = output.isAppleProRAWSupported && !isSafeMode
        // Следующий кадр можно снимать, пока система ещё дорабатывает предыдущий.
        output.isResponsiveCaptureEnabled = output.isResponsiveCaptureSupported && !isSafeMode
        if let connection = output.connection(with: .video) {
            disableMirroring(on: connection)
        }
        if device.activeFormat.isCameraLensSmudgeDetectionSupported, !isSafeMode {
            configure(device) {
                device.setCameraLensSmudgeDetectionEnabled(
                    true,
                    detectionInterval: CMTime(value: 60, timescale: 1)
                )
            }
        }
        photoOutput = output
    }

    /// Заранее выделяет память под оба вида снимка, чтобы первый кадр не задержался.
    func preparePhotoOutput() {
        guard let photoOutput else { return }
        photoOutput.setPreparedPhotoSettingsArray([
            makePhotoSettings(photoOutput, isFullSize: true),
            makePhotoSettings(photoOutput, isFullSize: false)
        ])
    }

    func makePhotoSettings(_ output: AVCapturePhotoOutput, isFullSize: Bool) -> AVCapturePhotoSettings {
        let proRAW = output.isAppleProRAWEnabled
            ? output.availableRawPhotoPixelFormatTypes.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
            : nil
        let settings: AVCapturePhotoSettings
        if let proRAW {
            settings = AVCapturePhotoSettings(rawPixelFormatType: proRAW)
        } else if output.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }
        settings.photoQualityPrioritization = .quality
        settings.maxPhotoDimensions = output.maxPhotoDimensions
        if !isFullSize, let device, let size = CaptureFormats.brightPhotoSize(of: device.activeFormat) {
            settings.maxPhotoDimensions = size
        }
        if output.supportedFlashModes.contains(.auto) {
            settings.flashMode = .auto
        }
        return settings
    }

    /// При хорошем свете выгоднее все 48 Мп, в полумраке — 12 Мп с крупными пикселями.
    func hasPlentyOfLight(_ device: AVCaptureDevice) -> Bool {
        device.iso <= device.activeFormat.minISO * 6
    }

    // MARK: Видео

    func configureVideo(_ video: CaptureFormats.Video) throws {
        let device = video.device
        session.automaticallyConfiguresCaptureDeviceForWideColor = !video.isHDR
        do {
            try device.lockForConfiguration()
        } catch {
            throw CameraError.cannotConfigure
        }
        device.activeFormat = video.format
        if video.isHDR {
            device.activeColorSpace = .HLG_BT2020
        }
        device.unlockForConfiguration()

        let hasFormat = setPixelFormat(video.isHDR
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        isHDRVideo = video.isHDR && hasFormat

        guard video.isCinematic, let cameraInput, cameraInput.isCinematicVideoCaptureSupported else { return }
        cameraInput.isCinematicVideoCaptureEnabled = true
        isCinematic = true
        let format = video.format
        if format.minSimulatedAperture > 0 {
            // f/2.8 — размытие заметное, но лицо целиком остаётся резким.
            cameraInput.simulatedAperture = min(max(2.8, format.minSimulatedAperture), format.maxSimulatedAperture)
        }
    }

    @discardableResult
    func setPixelFormat(_ format: OSType) -> Bool {
        guard videoOutput.availableVideoPixelFormatTypes.contains(format) else {
            EventLog.add("Формат кадра \(format) недоступен")
            return false
        }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        return true
    }

    /// Микрофон подключён только в режиме видео: в фото он не нужен
    /// и не должен останавливать музыку.
    func updateAudio(isOn: Bool) {
        if isOn {
            guard audioInput == nil,
                  let microphone = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: microphone),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            guard session.canAddOutput(audioOutput) else {
                session.removeInput(input)
                return
            }
            session.addOutput(audioOutput)
            if input.isMultichannelAudioModeSupported(.stereo) {
                input.multichannelAudioMode = .stereo
            }
            if input.isWindNoiseRemovalSupported {
                input.isWindNoiseRemovalEnabled = true
            }
            audioInput = input
        } else if let input = audioInput {
            session.removeOutput(audioOutput)
            session.removeInput(input)
            audioInput = nil
        }
    }

    // MARK: Соединения

    func configureConnections() {
        guard let connection = videoOutput.connection(with: .video) else { return }
        setRotation(CameraService.portraitAngle, on: connection)
        disableMirroring(on: connection)
        guard connection.isVideoStabilizationSupported, let format = device?.activeFormat else { return }
        // Более сильные режимы задерживают картинку, и видоискатель отставал бы от руки.
        let modes: [AVCaptureVideoStabilizationMode] = plan.mode == .video ? [.lowLatency, .standard] : []
        connection.preferredVideoStabilizationMode = modes.first {
            format.isVideoStabilizationModeSupported($0)
        } ?? .off
    }

    func setRotation(_ angle: CGFloat, on connection: AVCaptureConnection) {
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    /// Селфи отражается только на экране, а сохраняется как есть: надписи остаются читаемыми.
    func disableMirroring(on connection: AVCaptureConnection) {
        guard connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = false
    }

    // MARK: Экспозиция, частота, фокус

    /// Всё, что пресет решает за пользователя на уровне самой камеры.
    func applyDeviceSettings() {
        guard let device else { return }
        let duration = plan.mode == .video ? frameDuration(for: device.activeFormat) : .invalid
        let zoom = clampedZoom(displayZoom * CameraService.baseZoom(of: device), for: device)
        configure(device) {
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            let bias = min(
                max(plan.preset.exposureBias, device.minExposureTargetBias),
                device.maxExposureTargetBias
            )
            device.setExposureTargetBias(bias, completionHandler: nil)
            device.videoZoomFactor = zoom
            device.isSubjectAreaChangeMonitoringEnabled = true
        }
    }

    /// Частота пресета, если камера её умеет в этом режиме. Иначе решает камера.
    func frameDuration(for format: AVCaptureDevice.Format) -> CMTime {
        let rate = Double(plan.preset.videoFrameRate)
        if isCinematic {
            guard let range = format.videoFrameRateRangeForCinematicVideo,
                  range.minFrameRate <= rate, rate <= range.maxFrameRate else { return .invalid }
        }
        let isSupported = format.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= rate && rate <= $0.maxFrameRate
        }
        return isSupported ? CMTime(value: 1, timescale: plan.preset.videoFrameRate) : .invalid
    }

    func aim(_ device: AVCaptureDevice, at point: CGPoint) {
        configure(device) {
            if isCinematic {
                // Менять режим фокуса здесь запрещено: наводкой управляет киноразмытие.
                device.setCinematicVideoTrackingFocus(at: point, focusMode: .weak)
            } else if device.isFocusPointOfInterestSupported,
                      device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusPointOfInterest = point
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported,
               device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = point
                device.exposureMode = .continuousAutoExposure
            }
        }
    }

    func configure(_ device: AVCaptureDevice, _ changes: () -> Void) {
        do {
            try device.lockForConfiguration()
        } catch {
            EventLog.add("Камера занята: \(error.localizedDescription)")
            return
        }
        changes()
        device.unlockForConfiguration()
    }

    func logState(_ device: AVCaptureDevice) {
        let size = device.activeFormat.formatDescription.dimensions
        let photo = photoOutput.map {
            ", снимок до \($0.maxPhotoDimensions.width)×\($0.maxPhotoDimensions.height), ProRAW: \($0.isAppleProRAWEnabled ? "да" : "нет")"
        } ?? ""
        EventLog.add(
            "\(device.localizedName): \(size.width)×\(size.height), HDR: \(isHDRVideo ? "да" : "нет"), "
                + "киноразмытие: \(isCinematic ? "да" : "нет")\(photo)"
        )
    }
}

// MARK: - Зум

private extension CameraService {
    /// У составной камеры videoZoomFactor 1 — это сверхширокий объектив,
    /// а привычное 1× начинается с первого переключения объективов.
    static func baseZoom(of device: AVCaptureDevice) -> CGFloat {
        guard device.constituentDevices.first?.deviceType == .builtInUltraWideCamera,
              let first = device.virtualDeviceSwitchOverVideoZoomFactors.first else { return 1 }
        return CGFloat(first.doubleValue)
    }

    func zoomLimits(of device: AVCaptureDevice) -> ClosedRange<CGFloat> {
        var lower = device.minAvailableVideoZoomFactor
        var upper = min(device.maxAvailableVideoZoomFactor, CameraService.baseZoom(of: device) * 15)
        if isCinematic {
            lower = max(lower, device.activeFormat.videoMinZoomFactorForCinematicVideo)
            upper = min(upper, device.activeFormat.videoMaxZoomFactorForCinematicVideo)
        }
        return lower...max(lower, upper)
    }

    func clampedZoom(_ factor: CGFloat, for device: AVCaptureDevice) -> CGFloat {
        let limits = zoomLimits(of: device)
        return min(max(factor, limits.lowerBound), limits.upperBound)
    }

    func info() -> CameraInfo {
        guard let device else { return CameraInfo() }
        let base = CameraService.baseZoom(of: device)
        let limits = zoomLimits(of: device)
        let zoom = clampedZoom(displayZoom * base, for: device)
        var result = CameraInfo(zoom: zoom, baseZoom: base, zoomLimits: limits)
        guard plan.position == .back else { return result }

        // Кнопки стоят там, где кадр не растягивается: на объективах и на кропе из центра сенсора.
        let lenses = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let crops = device.activeFormat.secondaryNativeResolutionZoomFactors
        let factors: [CGFloat] = [limits.lowerBound, base, base * 2] + lenses + crops
        let steps = Set(factors.map { ($0 * 10).rounded() / 10 })
        result.zoomOptions = steps
            .filter { limits.contains($0) }
            .sorted()
            .prefix(6)
            .map { ZoomOption(factor: $0, display: $0 / base) }
        return result
    }
}
