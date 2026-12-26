import SwiftUI

@main
struct KadrApp: App {
    @State private var model = CameraModel()

    var body: some Scene {
        WindowGroup {
            CameraView(model: model)
                .preferredColorScheme(.dark)
        }
    }
}
