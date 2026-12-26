import CoreImage
import MetalKit
import SwiftUI

/// Живое превью уже с пресетом. Стандартный слой AVFoundation показывает
/// только исходную картинку, поэтому кадры рисуются здесь через Metal.
struct CameraPreview: UIViewRepresentable {
    let frames: FrameStore

    func makeCoordinator() -> Renderer {
        Renderer(frames: frames)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.delegate = context.coordinator
        view.framebufferOnly = false
        // Половинная точность и EDR: света в видоискателе ярче белого, как в готовом HDR-снимке.
        view.colorPixelFormat = .rgba16Float
        view.preferredFramesPerSecond = 60
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        if let layer = view.layer as? CAMetalLayer {
            layer.colorspace = ColorSpaces.working
            layer.wantsExtendedDynamicRangeContent = true
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    @MainActor
    final class Renderer: NSObject, MTKViewDelegate {
        let device: MTLDevice?
        private let frames: FrameStore
        private let commands: MTLCommandQueue?
        private let context: CIContext?

        init(frames: FrameStore) {
            let device = MTLCreateSystemDefaultDevice()
            let commands = device?.makeCommandQueue()
            self.frames = frames
            self.device = device
            self.commands = commands
            context = commands.map(Rendering.makeContext(queue:))
            super.init()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let size = view.drawableSize
            guard size.width > 0, size.height > 0, let context,
                  let frame = frames.take(),
                  let drawable = view.currentDrawable,
                  let buffer = commands?.makeCommandBuffer() else { return }

            let bounds = CGRect(origin: .zero, size: size)
            let target = CIRenderDestination(
                width: Int(size.width),
                height: Int(size.height),
                pixelFormat: view.colorPixelFormat,
                commandBuffer: buffer,
                mtlTextureProvider: { drawable.texture }
            )
            target.colorSpace = ColorSpaces.working
            _ = try? context.startTask(toRender: fit(frame, into: size), from: bounds, to: target, at: .zero)
            buffer.present(drawable)
            buffer.commit()
        }

        /// Заполняет экран кадром по центру, для фронтальной камеры отражает его как зеркало.
        private func fit(_ frame: FrameStore.Frame, into size: CGSize) -> CIImage {
            let extent = frame.image.extent
            let scale = max(size.width / extent.width, size.height / extent.height)
            var transform = CGAffineTransform(translationX: -extent.midX, y: -extent.midY)
                .concatenating(CGAffineTransform(scaleX: frame.isMirrored ? -scale : scale, y: scale))
            transform = transform
                .concatenating(CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
            return frame.image.transformed(by: transform)
        }
    }
}
