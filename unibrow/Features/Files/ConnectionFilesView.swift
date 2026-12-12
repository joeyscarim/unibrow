import SwiftUI

struct ConnectionFilesView: View {
    @EnvironmentObject private var smbStore: SMBStore
    @EnvironmentObject private var machinesStore: MachinesStore
    @Environment(\.filesNavigateToDepth) private var navigateToDepth
    let machine: Machine
    let share: SMBShare

    private var connection: SavedConnection {
        machine.smbConnection(for: share)
            ?? SavedConnection(id: share.id, name: share.displayName, host: machine.host, share: share.name, username: "", password: "")
    }

    /// The machine's name when it has one share, else the share's.
    private var title: String {
        (machine.smb?.shares.count ?? 0) > 1 ? share.displayName : machine.name
    }

    @State private var showGrid = true
    @State private var phase: ConnectionPhase = .connecting

    private enum ConnectionPhase: Equatable {
        case connecting
        case connected
        case failed(String)
    }

    var body: some View {
        Group {
            switch phase {
            case .connecting:
                ProgressView()
                    .accessibilityLabel("Connecting")

            case .connected:
                SMBDirectoryView(
                    path: "/",
                    title: title,
                    showGrid: $showGrid
                )
                .navigationDestination(for: SMBDirectoryDestination.self) { destination in
                    SMBDirectoryView(
                        path: destination.path,
                        title: destination.title,
                        showGrid: $showGrid
                    )
                    // Pushed folders don't always inherit this view's
                    // environment, so hand the breadcrumb its values directly.
                    .environment(\.filesRootTitle, title)
                    .environment(\.filesNavigateToDepth, navigateToDepth)
                }

            case .failed(let message):
                ContentUnavailableView(
                    "Not Connected",
                    systemImage: "externaldrive.badge.questionmark",
                    description: Text(message)
                )
            }
        }
        .environment(\.filesRootTitle, title)
        .task(id: connection.id) {
            if smbStore.isActiveConnection(connection) {
                phase = .connected
                return
            }

            phase = .connecting

            do {
                try await smbStore.connect(
                    using: connection,
                    password: machinesStore.password(for: machine, kind: .smb)
                )
                guard !Task.isCancelled else { return }
                phase = .connected
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
