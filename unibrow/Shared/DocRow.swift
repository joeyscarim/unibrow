import SwiftUI

/// One entry in a Settings → About → Guides → How Unibrow Works page: an icon, a title and a paragraph.
struct DocRow: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: systemImage)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
