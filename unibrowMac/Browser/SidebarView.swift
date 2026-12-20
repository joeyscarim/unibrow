import SwiftUI

/// Machines with their places, then favorite folders. A machine with one
/// place is a single row; one with several opens out to show them.
struct SidebarView: View {
    @ObservedObject var model: BrowserModel
    @Binding var machineForm: MachineFormRequest?

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var machines: MachinesStore
    @EnvironmentObject private var status: MachineStatusStore
    @EnvironmentObject private var pool: SSHConnectionPool
    @EnvironmentObject private var favorites: FavoriteFoldersStore

    /// Machines folded shut, by ID. They start open.
    @State private var collapsed: Set<UUID> = []
    @State private var machineToDelete: Machine?

    var body: some View {
        List(selection: $model.sidebarSelection) {
            Section("Machines") {
                ForEach(app.listedMachines) { machine in
                    rows(for: machine)
                }
            }

            let shown = favorites.favorites.filter { favorite in
                app.listedMachines.contains { $0.id == favorite.machineID && $0.place(withID: favorite.placeID) != nil }
            }
            if !shown.isEmpty {
                Section("Favorites") {
                    ForEach(shown) { favorite in
                        TwoLineLabel(title: favorite.name, detail: machineName(of: favorite)) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(.yellow)
                        }
                        .tag(SidebarItem.favorite(favorite.id))
                        .contextMenu {
                            Button("Remove from Favorites") { favorites.remove(favorite) }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button {
                    machineForm = MachineFormRequest()
                } label: {
                    Label("Add Machine", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add a machine")
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .confirmationDialog(
            "Delete “\(machineToDelete?.name ?? "")”?",
            isPresented: Binding(get: { machineToDelete != nil }, set: { if !$0 { machineToDelete = nil } }),
            presenting: machineToDelete
        ) { machine in
            Button("Delete Machine", role: .destructive) { machines.delete(machine) }
        } message: { _ in
            Text("This removes it from Unibrow on this Mac, with its saved passwords. Nothing on the machine itself is touched.")
        }
    }

    @ViewBuilder
    private func rows(for machine: Machine) -> some View {
        let places = machine.places
        if places.isEmpty {
            // Set up for the iPhone's terminal only: listed so it can be edited.
            TwoLineLabel(title: machine.name, detail: "Not set up for files") {
                ConnectionIconView(icon: machine.displayIcon, size: 18)
            }
            .help(machine.displayAddress(at: status.address(of: machine)))
            .foregroundStyle(.secondary)
            .contextMenu { machineMenu(machine) }
        } else if places.count == 1, let place = places.first {
            machineLabel(machine, showsDot: true, reachability: reachability(of: place, on: machine))
                .tag(SidebarItem.place(machineID: machine.id, placeID: machine.placeID(of: place)))
                .contextMenu { machineMenu(machine) }
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { !collapsed.contains(machine.id) },
                set: { isOpen in
                    if isOpen { collapsed.remove(machine.id) } else { collapsed.insert(machine.id) }
                }
            )) {
                ForEach(places, id: \.self) { place in
                    Label {
                        HStack(spacing: 6) {
                            Text(place.title)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            StatusDot(reachability: reachability(of: place, on: machine))
                        }
                    } icon: {
                        Image(systemName: icon(for: place))
                    }
                    .tag(SidebarItem.place(machineID: machine.id, placeID: machine.placeID(of: place)))
                }
            } label: {
                machineLabel(machine, showsDot: false, reachability: nil)
                    .contextMenu { machineMenu(machine) }
            }
        }
    }

    private func machineLabel(
        _ machine: Machine,
        showsDot: Bool,
        reachability: MachineStatusStore.Reachability?
    ) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(machine.name)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if showsDot {
                    StatusDot(reachability: reachability)
                }
            }
        } icon: {
            ConnectionIconView(icon: machine.displayIcon, size: 18)
        }
        .help(machine.displayAddress(at: status.address(of: machine)))
    }

    @ViewBuilder
    private func machineMenu(_ machine: Machine) -> some View {
        Button("Edit Machine…") { machineForm = MachineFormRequest(machine: machine) }
        if machine.ssh != nil {
            Button("Open in Terminal") { app.openInTerminal(machine) }
        }
        Divider()
        Button("Delete Machine…", role: .destructive) { machineToDelete = machine }
    }

    private func reachability(of place: MachinePlace, on machine: Machine) -> MachineStatusStore.Reachability? {
        switch place {
        case .share: app.reachability(of: machine, .smb)
        case .sftp: app.reachability(of: machine, .ssh)
        }
    }

    private func icon(for place: MachinePlace) -> String {
        switch place {
        case .share: "folder"
        case .sftp: "house"
        }
    }

    private func machineName(of favorite: FavoriteFolder) -> String {
        app.listedMachines.first { $0.id == favorite.machineID }?.name ?? ""
    }
}

/// A sidebar row with a smaller line under its name. A `Label` lines its icon
/// up with the first line of text, which leaves it sitting high beside two
/// lines; this moves it down to the middle of both.
private struct TwoLineLabel<Icon: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let icon: Icon

    /// How far the middle of both lines is below the middle of the first.
    @State private var drop: CGFloat = 0

    private static var lineSpacing: CGFloat { 1 }

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: Self.lineSpacing) {
                Text(title)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        drop = (height + Self.lineSpacing) / 2
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } icon: {
            icon.offset(y: drop)
        }
    }
}

/// Green when the machine answered the last check, red when it didn't, grey
/// while checking or before the first check.
struct StatusDot: View {
    let reachability: MachineStatusStore.Reachability?

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(label)
            .help(label)
    }

    private var color: Color {
        switch reachability {
        case .online: .green
        case .offline: .red
        case .checking, nil: .gray.opacity(0.5)
        }
    }

    private var label: String {
        switch reachability {
        case .online: "Answering"
        case .offline: "Not answering"
        case .checking: "Checking"
        case nil: "Not checked yet"
        }
    }
}
