import SwiftUI

/// Machines with their places and their terminal, then favorite folders. A
/// machine with only one of those is a single row; one with more opens out
/// to show them.
struct SidebarView: View {
    @ObservedObject var model: BrowserModel
    @Binding var machineForm: MachineFormRequest?
    /// In a sheet that's picking a folder: only places to go, and nothing
    /// that adds, edits or removes them.
    var isChooser = false

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var machines: MachinesStore
    @EnvironmentObject private var status: MachineStatusStore
    @EnvironmentObject private var pool: SSHConnectionPool
    @EnvironmentObject private var favorites: FavoriteFoldersStore
    @EnvironmentObject private var snippets: SSHSnippetsStore
    @Environment(\.openWindow) private var openWindow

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
                            if !isChooser {
                                openInNewTab(.favorite(favorite.id))
                                Divider()
                                Button("Remove from Favorites") { favorites.remove(favorite) }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isChooser {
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
        // Not in a sheet that's picking a folder: there's nothing to pick there.
        let hasTerminal = machine.appearsInTerminal && !isChooser
        if places.isEmpty, hasTerminal {
            machineLabel(machine, showsDot: true, reachability: app.reachability(of: machine, .ssh), detail: "Terminal")
                .tag(SidebarItem.terminal(machineID: machine.id))
                .contextMenu {
                    openInNewTab(.terminal(machineID: machine.id))
                    Divider()
                    machineMenu(machine)
                }
        } else if places.isEmpty {
            // Nothing to browse: listed so it can be edited.
            if !isChooser {
                TwoLineLabel(title: machine.name, detail: "Not set up for files") {
                    ConnectionIconView(icon: machine.displayIcon, size: 18)
                }
                .foregroundStyle(.secondary)
                .help(machine.displayAddress(at: status.address(of: machine)))
                .contextMenu { machineMenu(machine) }
            }
        } else if places.count == 1, !hasTerminal, let place = places.first {
            let item = SidebarItem.place(machineID: machine.id, placeID: machine.placeID(of: place))
            machineLabel(machine, showsDot: true, reachability: reachability(of: place, on: machine))
                .tag(item)
                .contextMenu {
                    if !isChooser {
                        openInNewTab(item)
                        Divider()
                    }
                    machineMenu(machine)
                }
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { !collapsed.contains(machine.id) },
                set: { isOpen in
                    if isOpen { collapsed.remove(machine.id) } else { collapsed.insert(machine.id) }
                }
            )) {
                ForEach(places, id: \.self) { place in
                    let item = SidebarItem.place(machineID: machine.id, placeID: machine.placeID(of: place))
                    childRow(place.title, icon: icon(for: place), reachability: reachability(of: place, on: machine))
                        .tag(item)
                        .contextMenu {
                            if !isChooser { openInNewTab(item) }
                        }
                }
                if hasTerminal {
                    let item = SidebarItem.terminal(machineID: machine.id)
                    // Filled while this window has a shell open there.
                    let isOpen = model.terminal(on: machine.id)?.phase == .connected
                    childRow("Terminal", icon: isOpen ? "apple.terminal.fill" : "apple.terminal", reachability: app.reachability(of: machine, .ssh))
                        .tag(item)
                        .help(isOpen ? "A shell is open in this window" : "Open a shell on \(machine.name) in this window")
                        .contextMenu {
                            openInNewTab(item)
                            quickActions(on: machine)
                        }
                }
            } label: {
                machineLabel(machine, showsDot: false, reachability: nil)
                    .contextMenu { machineMenu(machine) }
            }
        }
    }

    /// A row under a machine: one of its places, or its terminal.
    private func childRow(_ title: String, icon: String, reachability: MachineStatusStore.Reachability?) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                StatusDot(reachability: reachability)
            }
        } icon: {
            Image(systemName: icon)
        }
    }

    /// Opens a row in a new tab of this window: for a terminal, another shell.
    private func openInNewTab(_ item: SidebarItem) -> some View {
        Button("Open in New Tab") {
            if case .terminal(let machineID) = item {
                TerminalWindows.open(TerminalRequest(machineID: machineID), with: openWindow)
            } else {
                BrowserTabs.open(.item(item), with: openWindow)
            }
        }
    }

    @ViewBuilder
    private func quickActions(on machine: Machine) -> some View {
        Menu("Quick Actions") {
            QuickActionMenuItems(store: snippets, machines: app.terminalMachines, machine: machine) { snippet, machine in
                TerminalWindows.run(snippet, on: machine, with: openWindow)
            }
        }
    }

    /// A machine's own row. With `detail`, a second line under its name says
    /// what the row opens.
    @ViewBuilder
    private func machineLabel(
        _ machine: Machine,
        showsDot: Bool,
        reachability: MachineStatusStore.Reachability?,
        detail: String? = nil
    ) -> some View {
        if let detail {
            HStack(spacing: 6) {
                TwoLineLabel(title: machine.name, detail: detail) {
                    ConnectionIconView(icon: machine.displayIcon, size: 18)
                }
                if showsDot {
                    StatusDot(reachability: reachability)
                }
            }
            .help(machine.displayAddress(at: status.address(of: machine)))
        } else {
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
    }

    @ViewBuilder
    private func machineMenu(_ machine: Machine) -> some View {
        if !isChooser {
            Button("Edit Machine…") { machineForm = MachineFormRequest(machine: machine) }
            if machine.ssh != nil {
                Divider()
                if machine.appearsInTerminal {
                    quickActions(on: machine)
                }
                // For whoever would rather work there: it has their keys and settings.
                Button("Open in the Mac’s Terminal") { app.openInMacTerminal(machine) }
            }
            Divider()
            Button("Delete Machine…", role: .destructive) { machineToDelete = machine }
        }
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
