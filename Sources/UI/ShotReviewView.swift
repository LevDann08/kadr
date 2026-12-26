import AVKit
import SwiftUI

/// Просмотр последнего снимка с кнопкой «Поделиться».
struct ShotReviewView: View {
    let shot: Shot

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .allowedDynamicRange(.high)
                        .scaledToFit()
                } else if let player {
                    VideoPlayer(player: player)
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: shot.url)
                }
            }
        }
        .task { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        switch shot.mode {
        case .photo:
            // Уменьшенная HDR-копия: для экрана все 48 Мп не нужны.
            var configuration = UIImageReader.Configuration()
            configuration.prefersHighDynamicRange = true
            configuration.preferredThumbnailSize = CGSize(width: 2868, height: 2868)
            let reader = UIImageReader(configuration: configuration)
            image = await reader.image(contentsOf: shot.url) ?? shot.thumbnail
        case .video:
            let player = AVPlayer(url: shot.url)
            self.player = player
            player.play()
        }
    }
}
