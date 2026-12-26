import AVFoundation
import CoreImage

/// Вся работа с AVFoundation. Настройки сессии меняются на sessionQueue,
/// кадры и запись видео обрабатываются на mediaQueue.
final class CameraService: NSObject, @unchecked Sendable {
    let frames = FrameStore()

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "kadr.session")
    private let mediaQueue = DispatchQueue(label: "kadr.media", qos: .userInteractive)

    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    // Только на sessionQueue.
    private var device: AVCaptureDevice?
    private var cameraInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var position: AVCaptureDevice.Position = .back
    private var mode: CaptureMode = .photo
    private var preset: Preset = .cinema
    private var zoom: CGFloat = 1
    private var photoDelegates: [Int64: PhotoCaptureDelegate] = [:]

    // Только на mediaQueue.
    private var livePreset: Preset = .cinema
    private var isMirrored = false
    private var frameSize = CGSize.zero
    private var recorder: VideoRecorder?
    private let recordingContext = CIContext(options: [.cacheIntermediates: false])

    // MARK: - Запуск

    func start(preset: Preset) async throws -> CameraInfo {
        try await onSession {
            self.preset = preset
            self.mediaQueue.async { self.livePreset = preset }

            self.session.beginConfiguration()
            do {
                try self.installCamera(.back)
                try self.addOutputs()
            } catch {
                self.session.commitConfiguration()
                throw error
            }
            self.applySessionPreset()
            self.configureConnections()
            self.session.commitConfiguration()

            self.applyDeviceSettings()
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

    // MARK: - Переключения

    func select(_ preset: Preset) {
        mediaQueue.async { self.livePreset = preset }
        sessionQueue.async {
            self.preset = preset
            self.applyDeviceSettings()
        }
    }

    func setMode(_ mode: CaptureMode, withAudio: Bool) async throws -> CameraInfo {
        try await onSession {
            self.mode = mode
            self.session.beginConfiguration()
            self.applySessionPreset()
            self.updateAudio(isOn: mode == .video && withAudio)
            self.configureConnections()
            self.session.commitConfiguration()
            self.applyDeviceSettings()
            self.resetFrameSize()
            return self.info()
        }
    }

    func flipCamera() async throws -> CameraInfo {
        try await onSession {
            let old = self.position
            let new: AVCaptureDevice.Position = old == .back ? .front : .back
            self.session.beginConfiguration()
            do {
                try self.installCamera(new)
            } catch {
                self.session.commitConfiguration()
                throw error
            }
            self.applySessionPreset()
            self.configureConnections()
            self.session.commitConfiguration()
            self.applyDeviceSettings()
            self.resetFrameSize()
            return self.info()
        }
    }

    func setZoom(_ factor: CGFloat, animated: Bool) {
        sessionQueue.async {
            guard let device = self.device else { return }
            self.zoom = self.clampedZoom(factor, for: device)
            self.configure(device) {
                if animated {
                    device.ramp(toVideoZoomFactor: self.zoom, withRate: 8)
                } else {
                    device.videoZoomFactor = self.zoom
                }
            }
        }
    }

    /// Точка в координатах превью: от (0, 0) слева сверху до (1, 1) справа снизу.
    func focus(at point: CGPoint) {
        sessionQueue.async {
            guard let device = self.device else { return }
            // Превью повёрнуто на 90° относительно сенсора, а у фронтальной ещё и отражено.
            let isFront = self.position == .front
            let target = CGPoint(x: point.y, y: isFront ? point.x : 1 - point.x)
            self.aim(device, at: target)
        }
    }

    func resetFocus() {
        sessionQueue.async {
            guard let device = self.device else { return }
            self.aim(device, at: CGPoint(x: 0.5, y: 0.5))
        }
    }

    // MARK: - Съёмка

    func capturePhoto(onShutter: @escaping () -> Void) async throws -> RawPhoto {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                guard self.session.isRunning,
                      let connection = self.photoOutput.connection(with: .video),
                      connection.isEnabled, connection.isActive else {
                    continuation.resume(throwing: CameraError.notReady)
                    return
                }
                self.setRotation(self.captureAngle, on: connection)

                let preset = self.preset
                let settings = self.makePhotoSettings()
                let id = settings.uniqueID
                let delegate = PhotoCaptureDelegate(onShutter: onShutter) { result in
                    continuation.resume(with: result.map { RawPhoto(data: $0, preset: preset) })
                    self.sessionQueue.async { self.photoDelegates[id] = nil }
                }
                self.photoDelegates[id] = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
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
            return (rotation: rotation, frameRate: self.preset.videoFrameRate, audio: audio)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            mediaQueue.async {
                let result: Result<Void, Error> = Result {
                    guard self.recorder == nil, self.frameSize != .zero else {
                        throw CameraError.notReady
                    }
                    self.recorder = try VideoRecorder(
                        size: self.frameSize,
                        rotation: request.rotation,
                        frameRate: request.frameRate,
                        audioSettings: request.audio,
                        context: self.recordingContext
                    )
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
        let styled = livePreset.apply(to: source)
        frameSize = source.extent.size
        frames.put(FrameStore.Frame(image: styled, isMirrored: isMirrored))
        recorder?.appendVideo(styled, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }
}

// MARK: - Настройка сессии (только на sessionQueue)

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

    func resetFrameSize() {
        mediaQueue.async { self.frameSize = .zero }
    }

    func installCamera(_ newPosition: AVCaptureDevice.Position) throws {
        guard let newDevice = CameraService.findCamera(newPosition) else { throw CameraError.noCamera }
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
        position = newPosition
        rotation = AVCaptureDevice.RotationCoordinator(device: newDevice, previewLayer: nil)
        zoom = CameraService.baseZoom(of: newDevice)
        let mirrored = newPosition == .front
        mediaQueue.async { self.isMirrored = mirrored }
    }

    static func findCamera(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        // Тройная камера сама переключает объективы при зуме; остальные — запасные варианты.
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInWideAngleCamera, .builtInTrueDepthCamera, .builtInUltraWideCamera]
        for type in types {
            if let device = AVCaptureDevice.default(type, for: .video, position: position) {
                return device
            }
        }
        return nil
    }

    func addOutputs() throws {
        guard session.canAddOutput(photoOutput), session.canAddOutput(videoOutput) else {
            throw CameraError.cannotConfigure
        }
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .balanced

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: mediaQueue)
        session.addOutput(videoOutput)

        audioOutput.setSampleBufferDelegate(self, queue: mediaQueue)
    }

    func applySessionPreset() {
        let wanted: AVCaptureSession.Preset = mode == .photo ? .photo : .hd1920x1080
        session.sessionPreset = session.canSetSessionPreset(wanted) ? wanted : .high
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
            audioInput = input
        } else if let input = audioInput {
            session.removeOutput(audioOutput)
            session.removeInput(input)
            audioInput = nil
        }
    }

    func configureConnections() {
        if let connection = videoOutput.connection(with: .video) {
            setRotation(CameraService.portraitAngle, on: connection)
            disableMirroring(on: connection)
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = mode == .video ? .standard : .off
            }
        }
        if let connection = photoOutput.connection(with: .video) {
            disableMirroring(on: connection)
        }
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

    /// Всё, что пресет решает за пользователя на уровне самой камеры.
    func applyDeviceSettings() {
        guard let device else { return }
        configure(device) {
            let rate = preset.videoFrameRate
            let canUseRate = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate
            }
            let duration = mode == .video && canUseRate ? CMTime(value: 1, timescale: rate) : .invalid
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration

            let bias = min(max(preset.exposureBias, device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(bias, completionHandler: nil)

            zoom = clampedZoom(zoom, for: device)
            device.videoZoomFactor = zoom
            device.isSubjectAreaChangeMonitoringEnabled = true
        }
        updatePhotoSize(for: device)
    }

    /// 12 Мп: система сводит такой кадр из нескольких. 24 Мп требуют отложенной обработки.
    func updatePhotoSize(for device: AVCaptureDevice) {
        guard mode == .photo else { return }
        func area(_ size: CMVideoDimensions) -> Int { Int(size.width) * Int(size.height) }
        let sizes = device.activeFormat.supportedMaxPhotoDimensions
        let best = sizes.filter { area($0) <= 13_000_000 }.max { area($0) < area($1) }
        if let best, area(best) != area(photoOutput.maxPhotoDimensions) {
            photoOutput.maxPhotoDimensions = best
        }
    }

    func makePhotoSettings() -> AVCapturePhotoSettings {
        let settings = photoOutput.availablePhotoCodecTypes.contains(.hevc)
            ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            : AVCapturePhotoSettings()
        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        settings.photoQualityPrioritization = .balanced
        if photoOutput.supportedFlashModes.contains(.auto) {
            settings.flashMode = .auto
        }
        return settings
    }

    func aim(_ device: AVCaptureDevice, at point: CGPoint) {
        configure(device) {
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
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
            // Камеру на мгновение заняла система; следующая настройка применится как обычно.
            return
        }
        changes()
        device.unlockForConfiguration()
    }
}

// MARK: - Зум

private extension CameraService {
    /// У тройной камеры videoZoomFactor 1 — это сверхширокий объектив,
    /// а привычное 1× начинается с первого переключения объективов.
    static func baseZoom(of device: AVCaptureDevice) -> CGFloat {
        guard device.constituentDevices.first?.deviceType == .builtInUltraWideCamera,
              let first = device.virtualDeviceSwitchOverVideoZoomFactors.first else { return 1 }
        return CGFloat(first.doubleValue)
    }

    func clampedZoom(_ factor: CGFloat, for device: AVCaptureDevice) -> CGFloat {
        let longest = CameraService.baseZoom(of: device) * 10
        let upper = min(device.maxAvailableVideoZoomFactor, longest)
        return min(max(factor, device.minAvailableVideoZoomFactor), upper)
    }

    func info() -> CameraInfo {
        guard let device else { return CameraInfo() }
        let base = CameraService.baseZoom(of: device)
        guard position == .back else {
            return CameraInfo(zoomOptions: [], zoom: zoom, baseZoom: base)
        }
        let lenses = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let factors = Set([device.minAvailableVideoZoomFactor, base, base * 2] + lenses)
        let options = factors
            .filter { $0 <= device.maxAvailableVideoZoomFactor }
            .sorted()
            .map { ZoomOption(factor: $0, display: $0 / base) }
        return CameraInfo(zoomOptions: options, zoom: zoom, baseZoom: base)
    }
}
