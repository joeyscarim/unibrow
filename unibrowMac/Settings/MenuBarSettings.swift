import SwiftUI

/// Settings → Menu Bar: where Unibrow shows itself, opening at login, and
/// the commands in its menu.
struct MenuBarSettings: View {
    @EnvironmentObject private var presence: AppPresence
    @EnvironmentObject private var items: MenuBarItemsStore
    @EnvironmentObject private var app: AppModel
    /// Watched so a quick action's name, or its leaving, shows at once.
    @EnvironmentObject private var snippets: SSHSnippetsStore

    @State private var draft: MenuBarItemDraft?
    @State private var quickActionDraft: MenuBarItemDraft?
    @State private var itemToDelete: MenuBarItem?
    @State private var loginProblem: String?

    var body: some View {
        Form {
            Section {
                Picker("Show Unibrow in", selection: $presence.showIn) {
                    ForEach(AppPresence.ShowIn.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                Toggle("Open at Login", isOn: Binding(
                    get: { presence.opensAtLogin || presence.openAtLoginNeedsApproval },
                    set: { loginProblem = presence.setOpensAtLogin($0) }
                ))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(presence.showIn == .menuBar
                         ? "With the menu bar only, the Dock icon still shows while a window is open, so the app's menus are there to use."
                         : "Closing every window leaves Unibrow open, so transfers carry on.")
                    if let loginProblem {
                        Text(loginProblem).foregroundStyle(.red)
                    } else if presence.openAtLoginNeedsApproval {
                        HStack {
                            Text("macOS is waiting for you to allow it in System Settings.")
                            Button("Open Login Items") { SMAppServiceLink.open() }
                                .buttonStyle(.link)
                        }
                    }
                }
            }

            Section {
                if items.items.isEmpty {
                    Text("No commands yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(items.items) { item in
                    row(item)
                }
                HStack {
                    Button("Add a Command…") { draft = MenuBarItemDraft() }
                    Button("Add a Quick Action…") { quickActionDraft = MenuBarItemDraft() }
                }
            } header: {
                Text("Commands")
            } footer: {
                Text("A command runs on one of your machines, in its login shell, or a script of yours runs on this Mac. A quick action is one of your snippets, run on the machine you choose for it here; editing the snippet changes it here too. If sudo on a machine asks for a password, Unibrow asks you for it. A script runs without a terminal, so sudo in one needs a rule in /etc/sudoers.d that lets it run without a password.")
            }

            Section {
                LabeledContent("Scripts Folder") {
                    Button("Show in Finder") { MenuBarScripts.showFolder() }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Put your scripts for this Mac here and make them executable (chmod +x). They run as you, outside Unibrow's sandbox. Unibrow can run them but can't change them, or make the folder.")
                    if MenuBarScripts.folderExists {
                        Text(MenuBarScripts.folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "")
                            .textSelection(.enabled)
                    } else {
                        Text("It isn't there yet. To make it, run this in Terminal:")
                        Text(MenuBarScripts.makeFolderCommand)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $draft) { draft in
            MenuBarItemEditor(draft: draft)
        }
        .sheet(item: $quickActionDraft) { draft in
            MenuBarQuickActionEditor(draft: draft)
        }
        .confirmationDialog(
            "Remove “\(itemToDelete?.title ?? "")” from the menu bar?",
            isPresented: Binding(get: { itemToDelete != nil }, set: { if !$0 { itemToDelete = nil } }),
            presenting: itemToDelete
        ) { item in
            Button("Remove", role: .destructive) { items.delete(item) }
        } message: { item in
            if item.isQuickAction {
                Text("The quick action stays in your snippets.")
            } else if case .script = item.place {
                Text("The script itself stays in the scripts folder.")
            } else {
                Text("Nothing on the machine is changed.")
            }
        }
    }

    private func row(_ item: MenuBarItem) -> some View {
        HStack {
            Image(systemName: item.isQuickAction ? "bolt" : item.isToggle ? "switch.2" : "play")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                Text(subtitle(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Edit…") { edit(item) }
            Menu {
                Button("Move Up") { move(item, by: -1) }
                    .disabled(items.items.first?.id == item.id)
                Button("Move Down") { move(item, by: 1) }
                    .disabled(items.items.last?.id == item.id)
                Divider()
                Button("Remove…", role: .destructive) { itemToDelete = item }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { edit(item) }
    }

    private func edit(_ item: MenuBarItem) {
        if item.isQuickAction {
            quickActionDraft = MenuBarItemDraft(editing: item)
        } else {
            draft = MenuBarItemDraft(editing: item)
        }
    }

    private func subtitle(_ item: MenuBarItem) -> String {
        let place: String
        switch item.place {
        case .script(let name): place = "This Mac · \(name)"
        case .machine(let id): place = app.machine(withID: id)?.name ?? "Deleted Machine"
        }
        if item.isQuickAction {
            return item.quickAction == nil
                ? "Quick action deleted, so it's left out of the menu"
                : "Quick Action · \(place)"
        }
        return item.isToggle ? "\(place) · On and Off" : place
    }

    private func move(_ item: MenuBarItem, by offset: Int) {
        guard let index = items.items.firstIndex(where: { $0.id == item.id }) else { return }
        let target = index + offset
        guard items.items.indices.contains(target) else { return }
        // `move` puts it before the destination, so going down skips one more.
        items.move(from: IndexSet(integer: index), to: offset > 0 ? target + 1 : target)
    }
}

/// System Settings → General → Login Items.
enum SMAppServiceLink {
    static func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// A menu bar item on its way into the editor: a new one, or one to change.
struct MenuBarItemDraft: Identifiable {
    let id = UUID()
    var editing: MenuBarItem?
}

/// Makes or changes a menu bar item: its name, where it runs, whether it's an
/// action or a switch, and what it runs.
struct MenuBarItemEditor: View {
    @EnvironmentObject private var items: MenuBarItemsStore
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss

    /// Where it runs, as the picker has it.
    private enum Where: Hashable {
        case thisMac
        case machine(UUID)
    }

    private let editing: MenuBarItem?

    @State private var name: String
    @State private var place: Where
    @State private var script: String
    @State private var kind: MenuBarItem.Kind
    @State private var run: String
    @State private var turnOff: String
    @State private var check: String
    @State private var scripts: [String] = []

    init(draft: MenuBarItemDraft) {
        let item = draft.editing
        editing = item
        _name = State(initialValue: item?.name ?? "")
        switch item?.place {
        case .script(let file):
            _place = State(initialValue: .thisMac)
            _script = State(initialValue: file)
        case .machine(let id):
            _place = State(initialValue: .machine(id))
            _script = State(initialValue: "")
        case nil:
            _place = State(initialValue: .thisMac)
            _script = State(initialValue: "")
        }
        _kind = State(initialValue: item?.kind ?? .action)
        _run = State(initialValue: item?.run ?? "")
        _turnOff = State(initialValue: item?.turnOff ?? "")
        _check = State(initialValue: item?.check ?? "")
    }

    private var machines: [Machine] {
        app.listedMachines.filter { $0.sshConnection != nil }
    }

    private var isScript: Bool { place == .thisMac }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        if isScript { return !script.isEmpty }
        if kind == .toggle { return !trimmed(run).isEmpty && !trimmed(turnOff).isEmpty }
        return !trimmed(run).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text(kind == .toggle ? "Disable Sleep" : "Restart the Web Server"))
                }

                Section {
                    Picker("Runs on", selection: $place) {
                        Text("This Mac (a script)").tag(Where.thisMac)
                        if !machines.isEmpty { Divider() }
                        ForEach(machines) { machine in
                            Text(machine.name).tag(Where.machine(machine.id))
                        }
                    }
                    if isScript {
                        Picker("Script", selection: $script) {
                            if script.isEmpty || !scripts.contains(script) {
                                Text(script.isEmpty ? "Choose a Script" : "\(script) (not there)").tag(script)
                            }
                            ForEach(scripts, id: \.self) { name in
                                Text(name).tag(name)
                            }
                        }
                        HStack {
                            Spacer()
                            Button("Show Scripts Folder") { MenuBarScripts.showFolder() }
                            Button("Look Again") { scripts = MenuBarScripts.names() }
                        }
                    }
                } footer: {
                    Text(isScript
                         ? "Scripts run as you, outside Unibrow's sandbox, without a terminal: sudo in one needs a rule in /etc/sudoers.d that lets it run without a password."
                         : "The command runs in your login shell on the machine. If sudo asks for a password, Unibrow asks you for it, and doesn't keep it.")
                }

                Section {
                    Picker("Kind", selection: $kind) {
                        Text("Action").tag(MenuBarItem.Kind.action)
                        Text("On and Off").tag(MenuBarItem.Kind.toggle)
                    }
                    .pickerStyle(.segmented)
                    if kind == .action {
                        field(isScript ? "Arguments" : "Command", text: $run, prompt: isScript ? "" : "sudo systemctl restart nginx")
                    } else {
                        field(isScript ? "Turn on with" : "Turn on", text: $run, prompt: isScript ? "on" : "sudo pmset -a disablesleep 1")
                        field(isScript ? "Turn off with" : "Turn off", text: $turnOff, prompt: isScript ? "off" : "sudo pmset -a disablesleep 0")
                        field(isScript ? "Check with" : "Check", text: $check, prompt: isScript ? "status" : "pmset -g | grep -q 'SleepDisabled.*1'")
                    }
                } footer: {
                    Text(kindFooter)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(12)
        }
        .frame(width: 520, height: 600)
        .onAppear { scripts = MenuBarScripts.names() }
    }

    private var kindFooter: String {
        let given = isScript ? "The script is given these arguments, split at spaces (quotes keep words together). " : ""
        switch kind {
        case .action:
            return given + "Choosing it in the menu runs it. If it fails, Unibrow shows what it printed."
        case .toggle:
            return given + "It shows a checkmark while it's on. The check runs each time the menu opens: it's on when the check succeeds (ends with exit code 0). Without one, the checkmark is what Unibrow last did. A check can't ask for a password."
        }
    }

    /// A command's field: the command in a fixed-width font, its label not.
    private func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: Text(prompt), axis: .vertical)
                .labelsHidden()
                .font(.body.monospaced())
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .lineLimit(1...4)
        }
    }

    private func save() {
        let item = MenuBarItem(
            id: editing?.id ?? UUID(),
            name: trimmed(name),
            place: {
                switch place {
                case .thisMac: .script(script)
                case .machine(let id): .machine(id)
                }
            }(),
            kind: kind,
            run: trimmed(run),
            turnOff: kind == .toggle ? trimmed(turnOff) : "",
            check: kind == .toggle ? trimmed(check) : ""
        )
        if editing == nil {
            items.add(item)
        } else {
            items.update(item)
        }
        dismiss()
    }
}

/// Puts one of your quick actions in the menu bar, on the machine it's to run
/// on. One whose snippet folder is for a machine runs there; any other is
/// given a machine here.
struct MenuBarQuickActionEditor: View {
    @EnvironmentObject private var items: MenuBarItemsStore
    @EnvironmentObject private var snippets: SSHSnippetsStore
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss

    private let editing: MenuBarItem?
    @State private var snippetID: UUID?
    @State private var machineID: UUID?

    init(draft: MenuBarItemDraft) {
        editing = draft.editing
        _snippetID = State(initialValue: draft.editing?.quickActionID)
        if case .machine(let id) = draft.editing?.place {
            _machineID = State(initialValue: id)
        }
    }

    private var snippet: SSHSnippet? {
        snippets.quickActions.first { $0.id == snippetID }
    }

    /// The machine the chosen quick action's folder is for, which it always runs on.
    private var fixedMachine: Machine? {
        guard let id = snippets.folder(withID: snippet?.folderID)?.machineID else { return nil }
        return app.terminalMachines.first { $0.id == id }
    }

    private var machine: Machine? {
        fixedMachine ?? app.terminalMachines.first { $0.id == machineID }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Quick Action", selection: $snippetID) {
                        if snippet == nil {
                            Text("Choose a Quick Action").tag(UUID?.none)
                        }
                        ForEach(snippets.quickActions) { action in
                            Text(action.menuTitle).tag(UUID?.some(action.id))
                        }
                    }
                    if let fixedMachine {
                        LabeledContent("Runs on", value: fixedMachine.name)
                    } else {
                        Picker("Runs on", selection: $machineID) {
                            if machine == nil {
                                Text("Choose a Machine").tag(UUID?.none)
                            }
                            ForEach(app.terminalMachines) { machine in
                                Text(machine.name).tag(UUID?.some(machine.id))
                            }
                        }
                    }
                } footer: {
                    Text(footer)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(snippet == nil || machine == nil)
            }
            .padding(12)
        }
        .frame(width: 460, height: 300)
    }

    private var footer: String {
        if snippets.quickActions.isEmpty {
            return "You have no quick actions yet. Make a snippet a quick action in Settings → Snippets."
        }
        if app.terminalMachines.isEmpty {
            return "None of your machines is set up for SSH."
        }
        if let fixedMachine {
            return "Its snippet folder is for \(fixedMachine.name), so it runs there. It runs quietly: the menu says when it worked, and shows what it printed if it didn't."
        }
        return "It runs quietly on the machine you choose: the menu says when it worked, and shows what it printed if it didn't. One that's only typed opens a terminal with it at the prompt instead."
    }

    private func save() {
        guard let snippet, let machine else { return }
        let item = MenuBarItem.quickAction(snippet, on: machine.id, id: editing?.id ?? UUID())
        if editing == nil {
            items.add(item)
        } else {
            items.update(item)
        }
        dismiss()
    }
}
