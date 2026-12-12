import SwiftUI

/// The row every machine list uses, on three lines: the name, the address, then
/// a line of labels (where it is and how it connects, or whether it's up).
/// An optional detail line goes under them.
struct MachineRowLabel<Labels: View>: View {
    let icon: ConnectionIcon
    let name: String
    let address: String
    var detail: String?
    @ViewBuilder let labels: Labels

    /// The labels line is a fixed height so tags and status dots make rows the
    /// same height on every tab. Grows with Dynamic Type.
    @ScaledMetric(relativeTo: .caption) private var labelsHeight: CGFloat = 18

    var body: some View {
        HStack(spacing: 12) {
            ConnectionIconView(icon: icon, size: 34)

            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .lineLimit(1)

                Text(address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    labels
                }
                .frame(height: labelsHeight)

                if let detail {
                    Label(detail, systemImage: "link")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                }
            }

            Spacer(minLength: 0)
        }
    }
}

/// The labels line for Files, Terminal and Send To: the Local/Remote icon,
/// then a tag for each way of connecting, e.g. "⌂ SFTP SMB".
struct ConnectionTags: View {
    let host: String
    var setting: ConnectionLocationSetting = .automatic
    let tags: [String]

    var body: some View {
        ConnectionLocationBadge(host: host, setting: setting)

        HStack(spacing: 4) {
            ForEach(tags, id: \.self) { tag in
                CapsuleTag(text: tag)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Connects over \(tags.joined(separator: " and "))")
    }
}

/// A small grey capsule label, e.g. "SSH" or "All Machines".
struct CapsuleTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }
}
