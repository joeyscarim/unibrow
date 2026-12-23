import QuickLook
import SwiftUI

/// Asks for the machine form: a new machine, or one to edit.
struct MachineFormRequest: Identifiable {
    let id = UUID()
    var machine: Machine?
}

/// One browser window, or a tab of one: machines and favorites down the
/// side, and in the middle the open folder's files, with a terminal pane
/// under them when it's asked for (⌘J); or a machine's terminal.
struct BrowserWindow: View {
    /// What a tab starts by showing. nil for a window opened by itself.
    var tab: BrowserTab?

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var snippets: SSHSnippetsStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsView.tabKey) private var settingsTab = SettingsView.Tab.general
    @StateObject private var model = BrowserModel()

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model, machineForm: $model.machineForm)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            if let terminal = model.shownTerminal {
                TerminalPane(model: terminal)
                    // One view a shell: another machine's is a new one.
                    .id(ObjectIdentifier(terminal))
            } else {
                FilesAndPane(model: model, machineForm: $model.machineForm)
                    .searchable(text: $model.filter, placement: .toolbar, prompt: "Filter")
            }
        }
        .navigationTitle(model.title)
        .navigationSubtitle(model.subtitle)
        .toolbar { toolbar }
        .focusedSceneObject(model)
        // The terminal tab, or the pane while it has the keyboard: the
        // Terminal menu acts on it.
        .focusedSceneObject(model.keyboardTerminal)
        .background(WindowReader { window in
            model.window = window
            if let window { BrowserTabs.arrived(window, as: tab) }
        })
        .onAppear(perform: openTab)
        .onChange(of: model.sidebarSelection) { _, item in
            // A ⌘-click opens the row in a new tab, as in Finder.
            let event = NSApp.currentEvent
            let inNewTab = event.map { [.leftMouseDown, .leftMouseUp].contains($0.type) && $0.modifierFlags.contains(.command) } ?? false
            if let item {
                model.open(item, inNewTab: inNewTab)
            } else {
                model.sidebarCleared(inNewTab: inNewTab)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            // Not `onDisappear`, which also runs when the window is only out of sight.
            if let closing = notification.object as? NSWindow, closing === model.window { model.shutDown() }
        }
        .onReceive(app.windowRequests) { request in
            // Every browser window hears it. One answers, or each would open a window.
            guard !request.isTaken, model.window?.isVisible == true else { return }
            request.isTaken = true
            switch request.window {
            case .transfers: openWindow(id: UnibrowMacApp.transfersWindow)
            case .settings: openSettings()
            case .terminal(let terminal): TerminalWindows.open(terminal, with: openWindow)
            case .quickAction(let quickAction): openWindow(id: TerminalWindows.quickAction, value: quickAction)
            case .tab(let opening): BrowserTabs.open(opening, with: openWindow)
            }
        }
        .placePrompts(for: model)
        .sheet(item: $model.machineForm) { request in
            MachineForm(machine: request.machine)
        }
        .sheet(item: $model.copyRequest) { request in
            CopyToSheet(request: request, source: model)
        }
        .sheet(item: $model.newSnippet) { draft in
            SnippetEditor(draft: draft)
        }
        .quickLookPreview($model.previewURL)
    }

    /// Shows what the tab was opened for, once.
    private func openTab() {
        guard let opening = tab?.opening, model.sidebarSelection == nil, model.shownTerminal == nil else { return }
        switch opening {
        case .item(let item):
            model.start(with: item)
        case .location(let location):
            model.go(to: location)
        case .terminal(let request):
            model.showTerminal(on: request.machineID, request: request)
        case .moved(let request):
            if let terminal = app.takeMovingTerminal(for: request.token) { model.adopt(terminal) }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let terminal = model.shownTerminal {
            terminalToolbar(terminal)
        } else {
            filesToolbar
        }
        ToolbarItem {
            TransfersButton()
        }
    }

    @ToolbarContentBuilder private func terminalToolbar(_ terminal: TerminalModel) -> some ToolbarContent {
        ToolbarItem {
            Menu {
                SnippetMenuItems(store: snippets, machineID: terminal.request.machineID) { terminal.type($0) }
                    .disabled(!terminal.canType)
                Divider()
                Button("New Snippet…") { model.newSnippet = SnippetDraft() }
                Button("Edit Snippets…") {
                    settingsTab = .snippets
                    openSettings()
                }
            } label: {
                Label("Snippets", systemImage: "curlybraces")
            }
            .help("Type a saved command")
        }
        ToolbarItem {
            if terminal.phase == .connected {
                Button { terminal.disconnect() } label: { Label("Disconnect", systemImage: "bolt.horizontal.circle") }
                    .help("Close the connection")
            } else {
                Button { terminal.connect() } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                    .disabled(!terminal.canReconnect)
                    .help("Connect again")
            }
        }
        ToolbarItem {
            Button {
                TerminalWindows.open(TerminalRequest(machineID: terminal.request.machineID), with: openWindow)
            } label: {
                Label("New Terminal", systemImage: "plus.rectangle.on.rectangle")
            }
            .disabled(terminal.machine == nil)
            .help(terminal.machine.map { "Open another terminal on \($0.name), in a new tab" } ?? "Open another terminal")
        }
    }

    @ToolbarContentBuilder private var filesToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(!model.canGoBack)
                .help("Back")
            Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(!model.canGoForward)
                .help("Forward")
        }
        ToolbarItem {
            Picker("View", selection: $model.viewStyle) {
                Label("Icons", systemImage: "square.grid.2x2").tag(FileViewStyle.icons)
                Label("List", systemImage: "list.bullet").tag(FileViewStyle.list)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .help("Show the folder as icons or as a list")
        }
        ToolbarItemGroup {
            Button { model.chooseFilesToUpload() } label: { Label("Upload", systemImage: "arrow.up.circle") }
                .disabled(!model.isBrowsing)
                .help("Upload files and folders to this folder")
            Button { model.downloadSelection() } label: { Label("Download", systemImage: "arrow.down.circle") }
                .disabled(model.selection.isEmpty)
                .help("Download what's selected to your Downloads folder")
            Button { model.isNamingNewFolder = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                .disabled(!model.isBrowsing)
                .help("Make a folder here")
            Button { model.reload() } label: { Label("Reload", systemImage: "arrow.clockwise") }
                .disabled(model.location == nil)
                .help("Read this folder again")
        }
        ToolbarItem {
            Menu {
                Button(model.paneTerminal == nil ? "Show Terminal Pane" : "Hide Terminal Pane") { model.togglePane() }
                Button("New Terminal Tab") { openTerminalTab() }
            } label: {
                Label("Terminal", systemImage: "apple.terminal")
            } primaryAction: {
                openTerminalTab()
            }
            .disabled(!model.canShowPane)
            .help(terminalHelp)
        }
    }

    private func openTerminalTab() {
        guard let machine = model.machine, machine.appearsInTerminal else { return }
        TerminalWindows.open(model.newTerminalRequest(on: machine.id), with: openWindow)
    }

    private var terminalHelp: String {
        guard let machine = model.machine else { return "Open a terminal on this machine, in a new tab" }
        guard machine.appearsInTerminal else { return "\(machine.name) isn't set up to open terminals" }
        let place = model.terminalFolder == nil ? "on \(machine.name)" : "in this folder"
        return "Open a terminal \(place) in a new tab, or under the files (⌘J)"
    }
}

/// The files, and under them the pane with a shell on their machine while
/// it's showing. The line between them can be dragged; the pane's height is
/// remembered.
private struct FilesAndPane: View {
    @ObservedObject var model: BrowserModel
    @Binding var machineForm: MachineFormRequest?
    @AppStorage("mac_terminal_pane_height") private var paneHeight = 220.0
    @State private var dragStart: Double?

    /// Room the pane leaves for the files above it, and the least it takes.
    private static let filesHeight = 160.0
    private static let smallest = 90.0

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                BrowserDetail(model: model, machineForm: $machineForm)
                if let pane = model.paneTerminal {
                    divider(in: geometry.size.height)
                    VStack(spacing: 0) {
                        TerminalPaneBar(model: model, terminal: pane)
                        TerminalPane(model: pane, isPane: true, takesKeyboard: model.paneTakesKeyboard)
                            // One view a shell: another machine's is a new one.
                            .id(ObjectIdentifier(pane))
                    }
                    .frame(height: height(in: geometry.size.height))
                }
            }
        }
    }

    private func height(in total: Double, for wanted: Double? = nil) -> Double {
        let largest = max(Self.smallest, total - Self.filesHeight)
        return min(max(wanted ?? paneHeight, Self.smallest), largest)
    }

    private func divider(in total: Double) -> some View {
        Divider()
            .overlay {
                Color.clear
                    .frame(height: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = dragStart ?? height(in: total)
                                dragStart = start
                                paneHeight = height(in: total, for: start - drag.translation.height)
                            }
                            .onEnded { _ in dragStart = nil }
                    )
            }
            .zIndex(1)
    }
}

/// Along the top of the terminal pane: whose shell it is, and what can be
/// done with it.
private struct TerminalPaneBar: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject var terminal: TerminalModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "apple.terminal")
                .foregroundStyle(.secondary)
            Text(terminal.title)
                .fontWeight(.medium)
                .lineLimit(1)
            if !terminal.subtitle.isEmpty {
                Text(terminal.subtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button { model.paneGoToFolder() } label: { Label("Go to This Folder", systemImage: "arrow.turn.down.right") }
                .disabled(!model.paneCanGoToFolder)
                .help("Type the way to the folder showing above into the shell")
            Button { model.movePaneToNewTab() } label: { Label("Move to New Tab", systemImage: "macwindow.badge.plus") }
                .help("Move this shell to a tab of its own, as it is")
            Button { model.hidePane() } label: { Label("Hide", systemImage: "chevron.down") }
                .help("Hide the pane (⌘J). The shell stays open.")
            Button { model.closePaneShell() } label: { Label("Close", systemImage: "xmark") }
                .help("Close the shell")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.bar)
    }
}

/// What browsing a place can need to ask or say, in a window or in the Copy
/// To sheet: a server's key to trust, a password, a new folder's name, and
/// anything that went wrong.
private struct PlacePrompts: ViewModifier {
    @ObservedObject var model: BrowserModel

    func body(content: Content) -> some View {
        content
            .hostKeyTrustAlert(challenge: model.hostKeyChallenge) { model.resolveHostKey(trusted: $0) }
            .sheet(item: $model.passwordRequest) { request in
                PasswordSheet(machine: request.machine, kind: request.kind, message: request.message) { password, remember in
                    model.submitPassword(password, remember: remember, for: request)
                }
            }
            .sheet(isPresented: $model.isNamingNewFolder) {
                NewFolderSheet(model: model)
            }
            .alert(
                model.notice?.title ?? "",
                isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
                presenting: model.notice
            ) { _ in
                Button("OK") {}
            } message: { notice in
                Text(notice.message)
            }
    }
}

extension View {
    func placePrompts(for model: BrowserModel) -> some View {
        modifier(PlacePrompts(model: model))
    }
}

/// Opens the Transfers window, and shows whether anything's moving.
struct TransfersButton: View {
    @EnvironmentObject private var queue: TransferQueue
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: UnibrowMacApp.transfersWindow)
        } label: {
            Label("Transfers", systemImage: queue.activeCount > 0 ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle")
        }
        .help(queue.activeCount > 0 ? "Transfers (\(queue.activeCount) in progress)" : "Transfers")
    }
}

/// The middle of the window: where it is, the files there, and what's going on.
struct BrowserDetail: View {
    @ObservedObject var model: BrowserModel
    @Binding var machineForm: MachineFormRequest?
    @EnvironmentObject private var editing: EditSessions

    var body: some View {
        VStack(spacing: 0) {
            if !model.pathParts.isEmpty {
                PathBar(model: model)
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !editing.sessions.isEmpty {
                Divider()
                EditingStrip()
            }
            if model.location != nil {
                Divider()
                StatusBar(model: model)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .empty:
            WelcomeView(machineForm: $machineForm)
        case .loaded:
            files
                .overlay {
                    if model.entries.isEmpty {
                        emptyFolder.allowsHitTesting(false)
                    }
                }
        case .connecting, .loading, .failed, .needsPassword:
            PlaceStatus(model: model) { machineForm = MachineFormRequest(machine: $0) }
        }
    }

    @ViewBuilder private var files: some View {
        switch model.viewStyle {
        case .icons: FileIconView(model: model)
        case .list: FileTable(model: model)
        }
    }

    @ViewBuilder private var emptyFolder: some View {
        if model.filter.trimmingCharacters(in: .whitespaces).isEmpty {
            ContentUnavailableView(
                "This Folder Is Empty",
                systemImage: "folder",
                description: Text("Drag files here from Finder to upload them.")
            )
        } else {
            ContentUnavailableView.search(text: model.filter)
        }
    }
}

/// A place on its way to showing a folder: connecting, reading, or stopped
/// by a problem or a missing password.
struct PlaceStatus: View {
    @ObservedObject var model: BrowserModel
    /// Opens the machine's form, where there's one to open.
    var editMachine: ((Machine) -> Void)?

    var body: some View {
        switch model.phase {
        case .connecting(let name):
            ProgressView("Connecting to \(name)…")
        case .loading:
            ProgressView()
        case .failed(let message):
            ContentUnavailableView {
                Label(model.session == nil ? "Couldn't Connect" : "Couldn't Open This Folder", systemImage: "exclamationmark.triangle")
            } description: {
                ErrorMessageText(message)
            } actions: {
                Button("Try Again") { model.retry() }
                if model.session == nil {
                    Button("Enter Password…") { model.askForPassword() }
                    if let editMachine, let machine = model.machine {
                        Button("Edit Machine…") { editMachine(machine) }
                    }
                }
            }
        case .needsPassword(let name):
            ContentUnavailableView {
                Label("Password Needed", systemImage: "key")
            } description: {
                Text("Enter the password for \(name) to connect.")
            } actions: {
                Button("Enter Password…") { model.askForPassword() }
            }
        case .empty, .loaded:
            EmptyView()
        }
    }
}

/// The open folder's path, a part at a time. Each part goes to that folder.
struct PathBar: View {
    @ObservedObject var model: BrowserModel
    /// The star that makes the folder a favorite.
    var showsFavorite = true

    var body: some View {
        let parts = model.pathParts
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        let isLast = index == parts.count - 1
                        Button(part.name) { model.goInto(part.path) }
                            .buttonStyle(.plain)
                            .fontWeight(isLast ? .semibold : .regular)
                            .foregroundStyle(isLast ? .primary : .secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .help(part.path)
                    }
                }
                .padding(.leading, 10)
            }
            // A long path shows its end; a short one sits at the left.
            .defaultScrollAnchor(.trailing, for: .initialOffset)
            .defaultScrollAnchor(.trailing, for: .sizeChanges)
            .defaultScrollAnchor(.leading, for: .alignment)

            if model.isListing {
                ProgressView()
                    .controlSize(.small)
            }
            if showsFavorite {
                Button { model.toggleFavorite() } label: {
                    Image(systemName: model.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(model.isFavorite ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(model.isFavorite ? "Remove this folder from Favorites" : "Add this folder to Favorites")
            }
        }
        .padding(.trailing, 10)
        .frame(height: 30)
        .background(.bar)
    }
}

/// How many things are here and selected, and anything that's taking a while.
struct StatusBar: View {
    @ObservedObject var model: BrowserModel
    @EnvironmentObject private var queue: TransferQueue
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 8) {
            Text(summary)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            if queue.activeCount > 0 {
                Button {
                    openWindow(id: UnibrowMacApp.transfersWindow)
                } label: {
                    HStack(spacing: 5) {
                        if let fraction = queue.overallFraction {
                            ProgressView(value: fraction)
                                .progressViewStyle(.circular)
                                .controlSize(.small)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(queue.activeCount == 1 ? "1 transfer" : "\(queue.activeCount) transfers")
                    }
                }
                .buttonStyle(.plain)
                .help("Show the Transfers window")
            }
            if let activity = model.activity {
                ProgressView()
                    .controlSize(.small)
                Text(activity.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let cancel = activity.cancel {
                    Button("Stop", action: cancel)
                        .controlSize(.small)
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.bar)
    }

    private var summary: String {
        guard model.phase == .loaded else { return "" }
        let count = model.entries.count
        let items = count == 1 ? "1 item" : "\(count) items"
        guard !model.selection.isEmpty else { return items }
        let bytes = model.selection.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : $1.size ?? 0) }
        let size = bytes > 0 ? ", \(FileKinds.size(bytes))" : ""
        return "\(model.selection.count) of \(items) selected\(size)"
    }
}

/// Files open in other apps, with what's happened to their saves.
struct EditingStrip: View {
    @EnvironmentObject private var editing: EditSessions

    var body: some View {
        VStack(spacing: 0) {
            ForEach(editing.sessions) { session in
                HStack(spacing: 8) {
                    Image(systemName: icon(for: session.state))
                        .foregroundStyle(color(for: session.state))
                    Text(session.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(status(of: session))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(status(of: session))
                    Spacer(minLength: 8)
                    switch session.state {
                    case .failed:
                        Button("Try Again") { editing.tryAgain(session.id) }
                    case .changedOnServer:
                        Button("Replace Server Copy") { editing.replaceServerCopy(session.id) }
                    default:
                        EmptyView()
                    }
                    Button("Show") { editing.show(session.id) }
                        .help("Bring it forward in the app it's open in")
                    Button("Done") { editing.stop(session.id) }
                        .help("Stop uploading saves and delete the copy on this Mac. Save in the other app first.")
                }
                .controlSize(.small)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
        }
        .background(.bar)
    }

    private func status(of session: EditSessions.Session) -> String {
        switch session.state {
        case .watching:
            let app = session.appName.map { "Open in \($0). " } ?? ""
            return "\(app)Saving it uploads it to \(session.placeName)."
        case .uploading:
            return "Uploading your save to \(session.placeName)…"
        case .uploaded(let date):
            return "Saved to \(session.placeName) at \(date.formatted(date: .omitted, time: .standard))."
        case .failed(let message):
            return "Your save didn't upload. \(message.components(separatedBy: "\n").first ?? "")"
        case .changedOnServer:
            return "It changed on \(session.placeName) since you opened it, so your save hasn't been uploaded."
        }
    }

    private func icon(for state: EditSessions.Session.State) -> String {
        switch state {
        case .watching: "pencil.circle"
        case .uploading: "arrow.up.circle"
        case .uploaded: "checkmark.circle.fill"
        case .failed, .changedOnServer: "exclamationmark.triangle.fill"
        }
    }

    private func color(for state: EditSessions.Session.State) -> Color {
        switch state {
        case .watching, .uploading: .secondary
        case .uploaded: .green
        case .failed, .changedOnServer: .orange
        }
    }
}

/// What a window shows before anything's chosen.
struct WelcomeView: View {
    @Binding var machineForm: MachineFormRequest?
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var machines: MachinesStore

    var body: some View {
        if app.listedMachines.isEmpty {
            ContentUnavailableView {
                Label("No Machines Yet", systemImage: "externaldrive.badge.plus")
            } description: {
                Text("Add a machine to browse its files. If you use Unibrow on your iPhone, a backup file from it brings your machines and favorites over.")
            } actions: {
                Button("Add a Machine…") { machineForm = MachineFormRequest() }
                BackupImportButton()
            }
        } else {
            ContentUnavailableView(
                "Choose a Place",
                systemImage: "sidebar.left",
                description: Text("Pick a machine or a favorite in the sidebar.")
            )
        }
    }
}

/// Asks for a machine's password, in a browser, terminal or quick action
/// window. It goes in the Keychain unless told not to.
struct PasswordSheet: View {
    let machine: Machine
    let kind: MachinesStore.PasswordKind
    /// Why it's being asked for again, if it is.
    var message: String?
    /// Handed what was typed, and whether to remember it. Closes the sheet.
    let submit: (_ password: String, _ remember: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var remember = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ConnectionIconView(icon: machine.displayIcon, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Password for \(machine.name)")
                        .font(.headline)
                    Text(login)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit(password, remember) }
            Toggle("Remember it in my Keychain", isOn: $remember)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Connect") { submit(password, remember) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private var login: String {
        switch kind {
        case .smb:
            let user = machine.smb?.username ?? ""
            return user.isEmpty ? "File sharing" : "File sharing, signing in as \(user)"
        case .ssh:
            let user = machine.ssh?.username ?? ""
            return user.isEmpty ? "SSH" : "SSH, signing in as \(user)"
        }
    }
}

/// Asks what to call a new folder.
struct NewFolderSheet: View {
    @ObservedObject var model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = "untitled folder"
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Folder in “\(model.title)”")
                .font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(create)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { isFocused = true }
    }

    private func create() {
        let chosen = name
        dismiss()
        model.makeFolder(named: chosen)
    }
}

/// Tells its window to whoever asks, for sheets that AppKit presents.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.found = found
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {
        view.found = found
        DispatchQueue.main.async { found(view.window) }
    }

    final class Reader: NSView {
        var found: (NSWindow?) -> Void = { _ in }

        /// A window that's drawn once and never again is still found: this
        /// is when the view lands in it, which no later redraw has to say.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                self.found(window)
            }
        }
    }
}
