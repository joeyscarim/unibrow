import QuickLook
import SwiftUI

/// Asks for the machine form: a new machine, or one to edit.
struct MachineFormRequest: Identifiable {
    let id = UUID()
    var machine: Machine?
}

/// One browser window: machines and favorites down the side, the open
/// folder's files in the middle.
struct BrowserWindow: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @StateObject private var model = BrowserModel()

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model, machineForm: $model.machineForm)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            BrowserDetail(model: model, machineForm: $model.machineForm)
        }
        .navigationTitle(model.title)
        .navigationSubtitle(model.subtitle)
        .toolbar { toolbar }
        .searchable(text: $model.filter, placement: .toolbar, prompt: "Filter")
        .focusedSceneObject(model)
        .background(WindowReader { model.window = $0 })
        .onChange(of: model.sidebarSelection) { _, item in
            if let item { model.open(item) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            // Not `onDisappear`, which also runs when the window is only out of sight.
            if let closing = notification.object as? NSWindow, closing === model.window { model.shutDown() }
        }
        .onReceive(app.windowRequests) { request in
            switch request {
            case .transfers: openWindow(id: UnibrowMacApp.transfersWindow)
            case .settings: openSettings()
            }
        }
        .hostKeyTrustAlert(challenge: model.hostKeyChallenge) { model.resolveHostKey(trusted: $0) }
        .sheet(item: $model.passwordRequest) { request in
            PasswordSheet(request: request, model: model)
        }
        .sheet(isPresented: $model.isNamingNewFolder) {
            NewFolderSheet(model: model)
        }
        .sheet(item: $model.machineForm) { request in
            MachineForm(machine: request.machine)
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
        .quickLookPreview($model.previewURL)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(!model.canGoBack)
                .help("Back")
            Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(!model.canGoForward)
                .help("Forward")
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
            TransfersButton()
        }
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
        case .connecting(let name):
            ProgressView("Connecting to \(name)…")
        case .loading:
            ProgressView()
        case .loaded:
            FileTable(model: model)
                .overlay {
                    if model.entries.isEmpty {
                        emptyFolder.allowsHitTesting(false)
                    }
                }
        case .failed(let message):
            ContentUnavailableView {
                Label(model.session == nil ? "Couldn't Connect" : "Couldn't Open This Folder", systemImage: "exclamationmark.triangle")
            } description: {
                ErrorMessageText(message)
            } actions: {
                Button("Try Again") { model.retry() }
                if model.session == nil {
                    Button("Enter Password…") { model.askForPassword() }
                    if let machine = model.machine {
                        Button("Edit Machine…") { machineForm = MachineFormRequest(machine: machine) }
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

/// The open folder's path, a part at a time. Each part goes to that folder.
struct PathBar: View {
    @ObservedObject var model: BrowserModel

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
            Button { model.toggleFavorite() } label: {
                Image(systemName: model.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(model.isFavorite ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(model.isFavorite ? "Remove this folder from Favorites" : "Add this folder to Favorites")
            .padding(.trailing, 10)
        }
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

/// Asks for a machine's password. It goes in the Keychain unless told not to.
struct PasswordSheet: View {
    let request: BrowserModel.PasswordRequest
    @ObservedObject var model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var remember = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ConnectionIconView(icon: request.machine.displayIcon, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Password for \(request.machine.name)")
                        .font(.headline)
                    Text(login)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let message = request.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
            Toggle("Remember it in my Keychain", isOn: $remember)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Connect", action: submit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private var login: String {
        switch request.kind {
        case .smb:
            let user = request.machine.smb?.username ?? ""
            return user.isEmpty ? "File sharing" : "File sharing, signing in as \(user)"
        case .ssh:
            let user = request.machine.ssh?.username ?? ""
            return user.isEmpty ? "SSH" : "SSH, signing in as \(user)"
        }
    }

    private func submit() {
        model.submitPassword(password, remember: remember, for: request)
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

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { found(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { found(view.window) }
    }
}
