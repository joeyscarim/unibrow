import SwiftUI

/// A list row's address line with small protocol tags in front, e.g.
/// "SMB  nas.local/media". The tags always show in full; a long address is
/// shortened in the middle instead.
struct TaggedAddressLine: View {
    let tags: [String]
    let address: String

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(tags, id: \.self) { tag in
                    Text(tag)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Connects over \(tags.joined(separator: " and "))")

            Text(address)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
