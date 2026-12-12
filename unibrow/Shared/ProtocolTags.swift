import SwiftUI

/// The row every machine list uses: the name, then a line of labels (the
/// Local/Remote tag, then each service with its status). An optional address
/// line can go between them, and an optional detail line under them.
struct MachineRowLabel<Labels: View>: View {
    let icon: ConnectionIcon
    let name: String
    /// Hidden in the machine lists, which show just the name and labels; Known
    /// Hosts uses it for the fingerprint.
    var address: String?
    var detail: String?
    @ViewBuilder let labels: Labels

    /// The labels line is a fixed height so tags and status dots make rows the
    /// same height on every tab. Grows with Dynamic Type.
    @ScaledMetric(relativeTo: .caption) private var labelsHeight: CGFloat = 18

    var body: some View {
        HStack(spacing: 12) {
            ConnectionIconView(icon: icon, size: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .lineLimit(1)

                if let address {
                    Text(address)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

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

/// A dot and a name, e.g. "● SSH": green when the service answered the last
/// check, red when it didn't, grey while checking.
struct ServiceStatusLabel: View {
    let title: String
    let reachability: MachineStatusStore.Reachability?

    var body: some View {
        HStack(spacing: 5) {
            Group {
                if reachability == .checking {
                    // Grey, not the theme's accent: a green spinner reads as "online".
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.secondary)
                } else {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                }
            }
            .frame(width: 10, height: 10)

            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(accessibilityStatus)")
    }

    private var color: Color {
        switch reachability {
        case .online: .green
        case .offline: .red
        case .checking, nil: .gray
        }
    }

    private var accessibilityStatus: String {
        switch reachability {
        case .online: "online"
        case .offline: "not responding"
        case .checking: "checking"
        case nil: "unknown"
        }
    }
}

/// One of a machine's services with its status from the shared checks
/// (`MachineStatusStore`). An SSH connection that's open right now counts as
/// online, whatever the last check said.
struct MachineServiceStatus: View {
    let machine: Machine
    let service: MachineStatusStore.Service
    let title: String

    @EnvironmentObject private var status: MachineStatusStore
    @EnvironmentObject private var sshPool: SSHConnectionPool

    var body: some View {
        ServiceStatusLabel(
            title: title,
            reachability: service == .ssh && sshPool.isConnected(machine.id) ? .online : status.status(of: machine, service)
        )
    }
}
