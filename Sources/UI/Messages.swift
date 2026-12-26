import SwiftUI
import UIKit

/// Короткое сообщение поверх экрана, само исчезает.
struct MessageBanner: View {
    let message: CameraModel.Message?
    let onDismiss: () -> Void

    var body: some View {
        if let message {
            HStack(spacing: 12) {
                Text(message.text)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if message.offersSettings {
                    SettingsButton()
                }
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 16)
            .onTapGesture(perform: onDismiss)
            .task(id: message.id) {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { onDismiss() }
            }
        }
    }
}

/// Экран на случай, когда камера недоступна.
struct NoticeView: View {
    let symbol: String
    let title: String
    let text: String
    let offersSettings: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 44))
                .foregroundStyle(.yellow)
            Text(title).font(.title2.bold())
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if offersSettings {
                SettingsButton().buttonStyle(.borderedProminent)
            }
        }
        .padding(32)
    }
}

struct SettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Настройки") {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        }
        .fontWeight(.semibold)
    }
}
