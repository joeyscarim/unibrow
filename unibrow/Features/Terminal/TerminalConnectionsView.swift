import SwiftUI

/// The Terminal tab: machines with SSH, then quick actions (snippets that run
/// with one tap and show what they printed).
struct TerminalConnectionsView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @EnvironmentObject private var machineStatus: MachineStatusStore
    @Environment(\.appTheme) private var appTheme
    @StateObject private var sessionRegistry = SSHSessionRegistry()
    @State private var navigationPath: [SavedSSHConnection] = []
    @State private var editing: MachineSheet?
    @AppStorage(MachineListLayout.terminalStorageKey) private var layout = MachineListLayout.list
    /// A quick action that can run on any machine, waiting for one to be picked.
    @State private var quickActionToRun: SSHSnippet?
    @State private var snippetToEdit: SSHSnippet?
    /// The quick action running (or finished) in the output sheet.
    @State private var quickActionRun: QuickActionRun?
    /// Which machines' quick actions are expanded, as group IDs joined by ",".
    @AppStorage("terminal_expanded_quick_actions") private var expandedQuickActionGroups = ""

    /// The machine's terminal theme, or the app's if it doesn't have one.
    private func terminalTheme(forMachineID id: UUID) -> AppTheme {
        machinesStore.machine(withID: id)?.ssh?.terminalTheme.flatMap(AppTheme.init(rawValue:)) ?? appTheme
    }

    private var machines: [Machine] {
        machinesStore.machines.filter(\.appearsInTerminal)
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            MachineCollection(
                layout: layout,
                machines: machines,
                machinesTitle: "Machines"
            ) { machine in
                if let connection = machine.sshConnection {
                    NavigationLink(value: connection) {
                        machineLabel(machine, connection: connection)
                    }
                }
            } actions: { machine in
                Button {
                    editing = .edit(machine)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            } empty: {
                ContentUnavailableView {
                    Label("No Machines", systemImage: "apple.terminal")
                } description: {
                    Text("Add a computer or server with SSH turned on.")
                } actions: {
                    Button("Add Machine") {
                        editing = .add
                    }
                }
            } below: {
                quickActionsSection
            }
            // All machines, not just these: the checks are shared with the other tabs.
            .refreshable {
                await machineStatus.refresh(machinesStore.machines)
            }
            .task(id: machinesStore.machines) {
                await machineStatus.refresh(machinesStore.machines)
            }
            .navigationTitle("Terminal")
            .toolbar {
                if !machines.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        MachineLayoutToggle(layout: $layout)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = .add
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Machine")
                }
            }
            .navigationDestination(for: SavedSSHConnection.self) { connection in
                let theme = terminalTheme(forMachineID: connection.id)
                SSHSessionView(session: sessionRegistry.session(for: connection, pool: sshPool) {
                    machinesStore.password(forMachineID: connection.id, kind: .ssh)
                })
                // The machine's own terminal theme, if it has one.
                .environment(\.appTheme, theme)
                .tint(theme.accent)
            }
            .sheet(item: $editing) { sheet in
                NavigationStack {
                    switch sheet {
                    case .add: MachineFormView()
                    case .edit(let machine): MachineFormView(machine: machine)
                    }
                }
            }
            .sheet(item: $quickActionRun) { run in
                let theme = terminalTheme(forMachineID: run.connection.id)
                QuickActionOutputView(run: run) {
                    openTerminal(for: run)
                }
                // The machine's own terminal theme, like its terminal.
                .environment(\.appTheme, theme)
                .tint(theme.accent)
            }
            .sheet(item: $snippetToEdit) { snippet in
                NavigationStack {
                    EditSnippetView(snippetToEdit: snippet)
                }
            }
            .confirmationDialog(
                "Run “\(quickActionToRun?.displayName ?? "")” On",
                isPresented: Binding(
                    get: { quickActionToRun != nil },
                    set: { if !$0 { quickActionToRun = nil } }
                ),
                titleVisibility: .visible,
                presenting: quickActionToRun
            ) { snippet in
                ForEach(machines) { machine in
                    Button(machine.name) {
                        run(snippet, on: machine)
                    }
                }
            }
        }
        .onChange(of: navigationPath) { _, path in
            // Popping back to the list ends the session; switching tabs does not.
            sessionRegistry.closeSessions(keeping: Set(path.map(\.id)))
        }
    }

    // MARK: - Quick actions

    /// Quick actions that run on one machine, or (machine nil) on any.
    private struct QuickActionGroup: Identifiable {
        let machine: Machine?
        let snippets: [SSHSnippet]

        var id: String { machine?.id.uuidString ?? "any" }
        var title: String { machine?.name ?? "Any Machine" }
    }

    /// Quick actions grouped by machine, in the machines' order, then the ones
    /// for any machine.
    private var quickActionGroups: [QuickActionGroup] {
        let quickActions = snippetsStore.quickActions
        var groups = machines.compactMap { machine -> QuickActionGroup? in
            let snippets = quickActions.filter { self.machine(for: $0)?.id == machine.id }
            return snippets.isEmpty ? nil : QuickActionGroup(machine: machine, snippets: snippets)
        }
        let anyMachine = quickActions.filter { machine(for: $0) == nil }
        if !anyMachine.isEmpty {
            groups.append(QuickActionGroup(machine: nil, snippets: anyMachine))
        }
        return groups
    }

    /// Quick actions, one row per machine that expands to show its actions:
    /// rows in the list, small tiles otherwise.
    @ViewBuilder
    private var quickActionsSection: some View {
        let groups = quickActionGroups
        if !groups.isEmpty {
            switch layout {
            case .list:
                Section("Quick Actions") {
                    ForEach(groups) { group in
                        DisclosureGroup(isExpanded: isExpanded(group)) {
                            ForEach(group.snippets) { snippet in
                                quickActionButton(snippet)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        quickActionMenu(snippet, iconOnly: true)
                                    }
                            }
                        } label: {
                            QuickActionGroupLabel(machine: group.machine, title: group.title, count: group.snippets.count)
                        }
                    }
                }
            case .tiles:
                TileSectionHeader(title: "Quick Actions")
                    .padding(.top, 8)
                VStack(spacing: 12) {
                    ForEach(groups) { group in
                        let expanded = isExpanded(group)
                        Button {
                            withAnimation(.snappy) { expanded.wrappedValue.toggle() }
                        } label: {
                            HStack(spacing: 10) {
                                QuickActionGroupLabel(machine: group.machine, title: group.title, count: group.snippets.count)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        if expanded.wrappedValue {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                                ForEach(group.snippets) { snippet in
                                    quickActionButton(snippet)
                                        .buttonStyle(.plain)
                                        .contextMenu { quickActionMenu(snippet) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Whether a machine's quick actions are shown. Closed until opened, and
    /// remembered between launches.
    private func isExpanded(_ group: QuickActionGroup) -> Binding<Bool> {
        Binding(
            get: { expandedQuickActionGroups.split(separator: ",").contains { $0 == group.id } },
            set: { expanded in
                var ids = expandedQuickActionGroups.split(separator: ",").map(String.init).filter { $0 != group.id }
                if expanded { ids.append(group.id) }
                expandedQuickActionGroups = ids.joined(separator: ",")
            }
        )
    }

    private func quickActionButton(_ snippet: SSHSnippet) -> some View {
        Button {
            startQuickAction(snippet)
        } label: {
            QuickActionLabel(
                snippet: snippet,
                folder: snippetsStore.folder(withID: snippet.folderID),
                isTile: layout == .tiles
            )
        }
    }

    /// Edit and Remove, for the long-press menu, or as icons only when
    /// swiping a row (the names don't fit beside it).
    @ViewBuilder
    private func quickActionMenu(_ snippet: SSHSnippet, iconOnly: Bool = false) -> some View {
        Button {
            snippetToEdit = snippet
        } label: {
            if iconOnly {
                Image(systemName: "pencil")
            } else {
                Label("Edit", systemImage: "pencil")
            }
        }
        .accessibilityLabel("Edit")
        Button {
            snippetsStore.setQuickAction(snippet, false)
        } label: {
            if iconOnly {
                Image(systemName: "bolt.slash")
            } else {
                Label("Remove Quick Action", systemImage: "bolt.slash")
            }
        }
        .accessibilityLabel("Remove Quick Action")
        .tint(.orange)
    }

    /// The machine a quick action always runs on: its folder's machine, when
    /// the folder is for one machine and that machine is in this tab.
    private func machine(for snippet: SSHSnippet) -> Machine? {
        guard let id = snippetsStore.folder(withID: snippet.folderID)?.machineID else { return nil }
        return machines.first { $0.id == id }
    }

    /// Runs on the quick action's own machine, or the only machine, or asks which.
    private func startQuickAction(_ snippet: SSHSnippet) {
        if let machine = machine(for: snippet) {
            run(snippet, on: machine)
        } else if machines.count == 1, let only = machines.first {
            run(snippet, on: only)
        } else {
            quickActionToRun = snippet
        }
    }

    /// Runs it and shows the output in a sheet. A type-only snippet opens the
    /// machine's terminal instead and types it at the prompt, to be finished by hand.
    private func run(_ snippet: SSHSnippet, on machine: Machine) {
        guard let connection = machine.sshConnection else { return }
        let password = machinesStore.password(forMachineID: connection.id, kind: .ssh)

        guard snippet.runImmediately else {
            let session = sessionRegistry.session(for: connection, pool: sshPool) { password }
            session.sendWhenReady(snippet.terminalBytes)
            if navigationPath.last?.id != connection.id {
                navigationPath = [connection]
            }
            return
        }

        quickActionRun = QuickActionRun(
            snippet: snippet,
            machineName: machine.name,
            connection: connection,
            password: password,
            pool: sshPool
        )
    }

    /// Closes the output sheet and opens the machine's terminal, which picks up
    /// the connection the run was holding.
    private func openTerminal(for run: QuickActionRun) {
        let connection = run.connection
        quickActionRun = nil
        if navigationPath.last?.id != connection.id {
            navigationPath = [connection]
        }
    }

    // MARK: - Machines

    @ViewBuilder
    private func machineLabel(_ machine: Machine, connection: SavedSSHConnection) -> some View {
        switch layout {
        case .list:
            MachineRowLabel(icon: machine.displayIcon, name: machine.name, address: connection.displayAddress) {
                ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
                MachineServiceStatus(machine: machine, service: .ssh, title: "SSH")
            }
        case .tiles:
            MachineTileLabel(icon: machine.displayIcon, name: machine.name, address: connection.displayAddress) {
                ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
            } labels: {
                MachineServiceStatus(machine: machine, service: .ssh, title: "SSH")
            }
        }
    }
}

/// A quick action in the Terminal tab: its name, its command, and the
/// machine it runs on (or that it asks).
/// A machine's row in Quick Actions: its icon and name, and how many it has.
private struct QuickActionGroupLabel: View {
    /// Nil for the ones that run on any machine.
    let machine: Machine?
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            if let machine {
                ConnectionIconView(icon: machine.displayIcon, size: 28)
            } else {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            Text(title)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(count, format: .number)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct QuickActionLabel: View {
    let snippet: SSHSnippet
    /// The snippet's folder, whose emoji stands in for an icon.
    let folder: SnippetFolder?
    let isTile: Bool

    var body: some View {
        // Plain colors, not the button's tint: the theme's accent on every
        // name was too much.
        content
            .foregroundStyle(Color.primary)
    }

    @ViewBuilder
    private var content: some View {
        if isTile {
            VStack(alignment: .leading, spacing: 8) {
                icon
                name
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22, style: .continuous))
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 12) {
                icon
                name
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    /// Its folder's emoji, or the folder icon if the folder has none. Outside
    /// a folder: a bolt for one that runs, a text cursor for one that's only typed.
    @ViewBuilder
    private var icon: some View {
        Group {
            if let emoji = folder?.emoji {
                Text(emoji)
                    .font(.system(size: 18))
            } else {
                Image(systemName: folder != nil ? "folder.fill" : snippet.runImmediately ? "bolt.fill" : "character.cursor.ibeam")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 24)
        .accessibilityHidden(true)
    }

    /// Just the name, to keep the list short. The command shows when editing it.
    private var name: some View {
        Text(snippet.displayName)
            .lineLimit(1)
    }
}
