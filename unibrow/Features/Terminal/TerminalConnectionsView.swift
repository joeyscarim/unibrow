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
                machinesTitle: snippetsStore.quickActions.isEmpty ? nil : "Machines"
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
                QuickActionOutputView(run: run) {
                    openTerminal(for: run)
                }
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

    /// Quick actions: a section in the list, a grid of small tiles otherwise.
    @ViewBuilder
    private var quickActionsSection: some View {
        let quickActions = snippetsStore.quickActions
        if !quickActions.isEmpty {
            switch layout {
            case .list:
                Section("Quick Actions") {
                    ForEach(quickActions) { snippet in
                        quickActionButton(snippet)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                quickActionMenu(snippet)
                            }
                    }
                }
            case .tiles:
                TileSectionHeader(title: "Quick Actions")
                    .padding(.top, 8)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(quickActions) { snippet in
                        quickActionButton(snippet)
                            .buttonStyle(.plain)
                            .contextMenu { quickActionMenu(snippet) }
                    }
                }
            }
        }
    }

    private func quickActionButton(_ snippet: SSHSnippet) -> some View {
        Button {
            startQuickAction(snippet)
        } label: {
            QuickActionLabel(
                snippet: snippet,
                machineName: machine(for: snippet)?.name,
                isTile: layout == .tiles
            )
        }
    }

    @ViewBuilder
    private func quickActionMenu(_ snippet: SSHSnippet) -> some View {
        Button {
            snippetToEdit = snippet
        } label: {
            Label("Edit", systemImage: "pencil")
        }
        Button {
            snippetsStore.setQuickAction(snippet, false)
        } label: {
            Label("Remove Quick Action", systemImage: "bolt.slash")
        }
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
private struct QuickActionLabel: View {
    let snippet: SSHSnippet
    /// Nil when it can run on any machine.
    let machineName: String?
    let isTile: Bool

    var body: some View {
        if isTile {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    icon
                    Spacer(minLength: 4)
                    CapsuleTag(text: machineName ?? "Any Machine")
                }
                text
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
                text
                Spacer(minLength: 4)
                CapsuleTag(text: machineName ?? "Any Machine")
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    private var icon: some View {
        Image(systemName: snippet.runImmediately ? "bolt.fill" : "character.cursor.ibeam")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Color.orange.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(snippet.displayName)
                .foregroundStyle(.primary)
                .lineLimit(1)
            if !snippet.name.isEmpty {
                Text(snippet.command)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
