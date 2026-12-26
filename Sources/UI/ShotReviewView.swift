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
                    Image(uiImage: image).resizable().scaledToFit()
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
            // Уменьшенная копия: для экрана полный размер не нужен.
            let full = UIImage(contentsOfFile: shot.url.path)
            image = await full?.byPreparingThumbnail(ofSize: fittedSize(full?.size)) ?? shot.thumbnail
        case .video:
            let player = AVPlayer(url: shot.url)
            self.player = player
            player.play()
        }
    }

    private func fittedSize(_ size: CGSize?) -> CGSize {
        guard let size, size.width > 0, size.height > 0 else { return CGSize(width: 1, height: 1) }
        let scale = min(1, 2868 / max(size.width, size.height))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}
