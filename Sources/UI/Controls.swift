import SwiftUI

struct PresetPicker: View {
    let selected: Preset
    let isLocked: Bool
    let onSelect: (Preset) -> Void
    let onHintHold: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(Preset.allCases) { preset in
                    button(for: preset)
                }
            }
            Text(selected.hint)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .onLongPressGesture(minimumDuration: 1.5, perform: onHintHold)
        }
        .padding(.horizontal, 16)
        .disabled(isLocked)
        .opacity(isLocked ? 0.4 : 1)
    }

    private func button(for preset: Preset) -> some View {
        let isSelected = preset == selected
        return Button {
            onSelect(preset)
        } label: {
            Label(preset.title, systemImage: preset.symbol)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 46)
                .foregroundStyle(isSelected ? Color.black : Color.white)
                .background(isSelected ? preset.tint : Color.white.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint(preset.hint)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension Preset {
    var tint: Color {
        switch self {
        case .cinema: Color(red: 0.95, green: 0.66, blue: 0.36)
        case .sun: Color(red: 1.0, green: 0.84, blue: 0.35)
        case .overcast: Color(red: 0.62, green: 0.76, blue: 0.9)
        }
    }
}

struct ModePicker: View {
    let selected: CaptureMode
    let onSelect: (CaptureMode) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(CaptureMode.allCases) { mode in
                let isSelected = mode == selected
                Button(mode.title) { onSelect(mode) }
                    .font(.subheadline.weight(isSelected ? .bold : .regular))
                    .foregroundStyle(isSelected ? Color.yellow : Color.white.opacity(0.7))
                    .frame(minWidth: 84, minHeight: 44)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

struct ShutterButton: View {
    let mode: CaptureMode
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(.white, lineWidth: 4)
                RoundedRectangle(cornerRadius: isRecording ? 8 : 32)
                    .fill(mode == .photo ? Color.white : Color.red)
                    .frame(width: isRecording ? 32 : 64, height: isRecording ? 32 : 64)
            }
            .frame(width: 78, height: 78)
            .contentShape(Circle())
            .animation(.snappy(duration: 0.2), value: isRecording)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var label: String {
        if mode == .photo { return "Сделать фото" }
        return isRecording ? "Остановить запись" : "Начать запись"
    }
}

struct ThumbnailButton: View {
    let shot: Shot?
    let isDeveloping: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let image = shot?.thumbnail {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.white.opacity(0.14)
                }
            }
            .frame(width: 56, height: 56)
            .overlay {
                if isDeveloping {
                    ZStack {
                        Color.black.opacity(0.45)
                        ProgressView().tint(.white)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(shot == nil)
        .accessibilityLabel(isDeveloping ? "Снимок обрабатывается" : "Последний снимок")
    }
}

/// Время записи. Место под него занято всегда, чтобы экран не прыгал.
struct RecordingBadge: View {
    let start: Date?

    var body: some View {
        ZStack {
            if let start {
                TimelineView(.periodic(from: start, by: 1)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(start))
                    Text(Duration.seconds(elapsed).formatted(.time(pattern: .minuteSecond)))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(.red, in: Capsule())
                }
            }
        }
        .frame(height: 30)
    }
}
