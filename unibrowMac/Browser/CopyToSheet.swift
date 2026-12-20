import SwiftUI

/// Copy To…: picks a folder, in any place, to copy what's selected into.
///
/// The sheet is a small browser of its own (`request.chooser`), so it
/// connects, asks for passwords and reads folders exactly as a window does.
/// Copy Here hands the folder back to the window the files are in, which
/// queues the copies.
///
/// When the machine the things are on has SSH, the sheet also asks how to
/// copy: through this Mac, or by having that machine send them itself.
struct CopyToSheet: View {
    let request: BrowserModel.CopyRequest
    /// The window the things being copied are in.
    @ObservedObject var source: BrowserModel
    @ObservedObject private var chooser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    /// The way last chosen. It only counts where it can be done.
    @AppStorage(BrowserModel.copiesDirectlyKey) private var prefersDirect = false

    init(request: BrowserModel.CopyRequest, source: BrowserModel) {
        self.request = request
        self.source = source
        chooser = request.chooser
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                SidebarView(model: chooser, machineForm: .constant(nil), isChooser: true)
                    .frame(width: 220)
                Divider()
                VStack(spacing: 0) {
                    if !chooser.pathParts.isEmpty {
                        PathBar(model: chooser, showsFavorite: false)
                        Divider()
                    }
                    folder
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            footer
        }
        .frame(width: 720, height: 480)
        .onChange(of: chooser.sidebarSelection) { _, item in
            if let item { chooser.open(item) }
        }
        .placePrompts(for: chooser)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text(request.entries.count == 1 ? "Copy “\(request.entries[0].name)” to…" : "Copy \(request.entries.count) items to…")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if source.canSendDirectly {
                    Picker("How to copy", selection: $prefersDirect) {
                        Text("Through This Mac").tag(false)
                        Text("Directly from \(sourceName)").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .help("Through this Mac, or by having \(sourceName) send it itself")
                }
            }
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                // Room for two lines either way, so the list below doesn't
                // move as folders are picked.
                .lineLimit(2, reservesSpace: source.canSendDirectly)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var sourceName: String {
        source.machine?.name ?? "the machine"
    }

    /// Why the folder that's chosen can't be sent to directly, if it can't.
    private var obstacle: String? {
        request.destination.flatMap { source.whyNotDirectly(to: $0) }
    }

    /// The machine the things are on is to send them itself.
    private var isDirect: Bool {
        source.canSendDirectly && prefersDirect && obstacle == nil
    }

    private var note: String {
        let throughThisMac = "goes through this Mac, so keep Unibrow open until it's done."
        guard source.canSendDirectly, prefersDirect else {
            return "The copy \(throughThisMac) The original stays where it is."
        }
        if let obstacle {
            return "\(obstacle) This copy \(throughThisMac)"
        }
        let unattended = "It doesn't pass through this Mac, and carries on if Unibrow closes."
        if let destination = request.destination, destination.location.machineID != source.location?.machineID {
            return "\(sourceName) sends it straight to \(destination.machineName) over SSH. \(unattended)"
        }
        return "\(sourceName) does the copying itself. \(unattended)"
    }

    @ViewBuilder private var folder: some View {
        switch chooser.phase {
        case .empty:
            ContentUnavailableView(
                "Choose Where to Copy To",
                systemImage: "sidebar.left",
                description: Text("Pick a machine or a favorite on the left, then open the folder you want.")
            )
        case .loaded:
            FolderList(model: chooser)
        case .connecting, .loading, .failed, .needsPassword:
            PlaceStatus(model: chooser)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("New Folder…") { chooser.isNamingNewFolder = true }
                .disabled(!chooser.isBrowsing)
            if let destination = request.destination {
                Text("Into “\(destination.folderName)” on \(destination.machineName)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Copy Here") { source.copyToChosenFolder(directly: isDirect) }
                .keyboardShortcut(.defaultAction)
                .disabled(request.destination == nil)
        }
        .padding(12)
    }
}

/// A folder's contents with only its folders to pick from: one click selects
/// a folder, two open it. The files are there to show what's in it.
private struct FolderList: View {
    @ObservedObject var model: BrowserModel

    var body: some View {
        ScrollViewReader { scroller in
            List(selection: selectedPath) {
                ForEach(model.entries) { entry in
                    Label {
                        Text(entry.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } icon: {
                        Image(nsImage: FileKinds.icon(for: entry))
                            .resizable()
                            .frame(width: 16, height: 16)
                    }
                    .opacity(entry.isDirectory ? 1 : 0.45)
                    .selectionDisabled(!entry.isDirectory)
                    .tag(entry.path)
                }
            }
            .contextMenu(forSelectionType: String.self) { _ in
            } primaryAction: { paths in
                if let path = paths.first, isFolder(path) { model.goInto(path) }
            }
            .onChange(of: model.entries) { _, entries in
                // A folder that was just made is selected: scroll to it too.
                guard let path = model.revealPath, entries.contains(where: { $0.path == path }) else { return }
                scroller.scrollTo(path)
                model.revealPath = nil
            }
        }
        .overlay {
            if model.entries.isEmpty {
                ContentUnavailableView("This Folder Is Empty", systemImage: "folder")
                    .allowsHitTesting(false)
            }
        }
    }

    private func isFolder(_ path: String) -> Bool {
        model.entries.contains { $0.path == path && $0.isDirectory }
    }

    /// The one folder selected, as the list wants it.
    private var selectedPath: Binding<String?> {
        Binding(
            get: { model.selection.first?.path },
            set: { path in model.selection = model.entries.filter { $0.path == path && $0.isDirectory } }
        )
    }
}
