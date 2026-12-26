import AVFoundation
import AVKit
import SwiftUI

struct CameraView: View {
    let model: CameraModel

    @Environment(\.scenePhase) private var scenePhase
    @State private var reviewedShot: Shot?
    @State private var isShowingDiagnostics = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .task { await model.start() }
        .task { await model.watchInterruptions() }
        .task { await model.watchRuntimeErrors() }
        .task { await model.watchSubjectChanges() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.appBecameActive()
            case .background: model.appWentToBackground()
            default: break
            }
        }
        .fullScreenCover(item: $reviewedShot) { ShotReviewView(shot: $0) }
        .sheet(isPresented: $isShowingDiagnostics) { DiagnosticsView() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.status {
        case .denied:
            NoticeView(
                symbol: "camera.fill",
                title: "Нужен доступ к камере",
                text: "Разрешите его в настройках, и можно будет снимать.",
                offersSettings: true
            )
        case .failed(let reason):
            NoticeView(
                symbol: "exclamationmark.triangle.fill",
                title: "Камера не запустилась",
                text: reason,
                offersSettings: false
            )
        case .starting, .ready:
            camera
        }
    }

    private var camera: some View {
        VStack(spacing: 14) {
            RecordingBadge(start: model.recordingStart)
            ViewfinderView(model: model)
                .frame(maxHeight: .infinity)
            PresetPicker(
                selected: model.preset,
                isLocked: model.isRecording,
                onSelect: { preset in Task { await model.select(preset) } },
                onHintHold: { isShowingDiagnostics = true }
            )
            controls
            ModePicker(selected: model.mode) { mode in
                Task { await model.select(mode) }
            }
            .opacity(model.isRecording ? 0 : 1)
            .disabled(model.isRecording)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .top) { MessageBanner(message: model.message) { model.message = nil } }
        // Кнопка управления камерой и кнопки громкости тоже снимают.
        .onCameraCaptureEvent { event in
            guard event.phase == .ended, reviewedShot == nil else { return }
            Task { await model.shutter() }
        }
        .sensoryFeedback(.selection, trigger: model.preset)
        .sensoryFeedback(.impact, trigger: model.isRecording)
    }

    private var controls: some View {
        HStack {
            ThumbnailButton(shot: model.lastShot, isDeveloping: model.isDeveloping) { reviewedShot = model.lastShot }
                .opacity(model.isRecording ? 0 : 1)
                .disabled(model.isRecording)
            Spacer()
            ShutterButton(mode: model.mode, isRecording: model.isRecording) {
                Task { await model.shutter() }
            }
            .disabled(!model.canShoot)
            Spacer()
            Button {
                Task { await model.flipCamera() }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 22))
                    .frame(width: 56, height: 56)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel("Сменить камеру")
            .opacity(model.isRecording ? 0 : 1)
            .disabled(model.isRecording)
        }
        .padding(.horizontal, 32)
    }
}
