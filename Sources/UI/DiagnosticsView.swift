import SwiftUI

/// Служебный экран для тестов. Открывается долгим нажатием на подсказку под пресетами.
struct DiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var report = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(report)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
            .navigationTitle("Диагностика")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: report)
                }
            }
        }
        .onAppear { report = Diagnostics.report() }
    }
}
