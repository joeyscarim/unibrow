import SwiftUI

extension View {
    /// Inline nav title with the owning tab's icon beside it (e.g. 📁 Add Connection, 🖥 Edit Connection),
    /// so the Files and Terminal forms share wording but stay distinguishable.
    func connectionFormTitle(_ title: String, systemImage: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Image(systemName: systemImage)
                            .foregroundStyle(.secondary)
                        Text(title)
                    }
                    .font(.headline)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
    }
}
