import SwiftUI

/// Окно видоискателя: живая картинка, касание для фокуса, щипок для зума.
struct ViewfinderView: View {
    let model: CameraModel

    @State private var focusPoint: CGPoint?
    @State private var pinchStart: CGFloat?
    @State private var isBlinking = false

    var body: some View {
        Color.black
            .aspectRatio(model.mode.aspectRatio, contentMode: .fit)
            .overlay { CameraPreview(frames: model.frames) }
            .overlay { touchArea }
            .overlay { focusRing }
            .overlay { Color.black.opacity(isBlinking ? 0.8 : 0).allowsHitTesting(false) }
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(alignment: .bottom) { zoomButtons.padding(.bottom, 12) }
            .onChange(of: model.shutterCount) { blink() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Видоискатель")
    }

    private var touchArea: some View {
        GeometryReader { geometry in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture().onEnded { tap in
                        focus(at: tap.location, in: geometry.size)
                    }
                )
                .simultaneousGesture(pinch)
        }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchStart ?? model.zoom
                pinchStart = start
                model.setZoom(start * value.magnification, animated: false)
            }
            .onEnded { _ in pinchStart = nil }
    }

    @ViewBuilder
    private var focusRing: some View {
        if let focusPoint {
            RoundedRectangle(cornerRadius: 10)
                .stroke(.yellow, lineWidth: 1.5)
                .frame(width: 76, height: 76)
                .position(focusPoint)
                .allowsHitTesting(false)
                .task(id: focusPoint) {
                    try? await Task.sleep(for: .seconds(1.2))
                    if !Task.isCancelled { self.focusPoint = nil }
                }
        }
    }

    private var zoomButtons: some View {
        HStack(spacing: 6) {
            ForEach(model.zoomOptions) { option in
                let isSelected = option == selectedZoom
                Button {
                    model.setZoom(option.factor, animated: true)
                } label: {
                    Text(isSelected ? zoomText(model.zoom / model.baseZoom) + "×" : zoomText(option.display))
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.yellow : Color.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(isSelected ? 0.6 : 0.35), in: Circle())
                }
                .accessibilityLabel("Приближение \(zoomText(option.display))")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    /// Подсвечивается ближайшая кнопка, до которой зум уже дошёл.
    private var selectedZoom: ZoomOption? {
        model.zoomOptions.last { $0.factor <= model.zoom + 0.01 } ?? model.zoomOptions.first
    }

    private func zoomText(_ value: CGFloat) -> String {
        Double(value).formatted(.number.precision(.fractionLength(0...1)))
    }

    private func focus(at location: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        focusPoint = location
        model.focus(at: CGPoint(x: location.x / size.width, y: location.y / size.height))
    }

    private func blink() {
        isBlinking = true
        Task {
            // Затемнение должно успеть появиться на экране, прежде чем начнёт гаснуть.
            try? await Task.sleep(for: .milliseconds(60))
            withAnimation(.easeOut(duration: 0.25)) { isBlinking = false }
        }
    }
}
