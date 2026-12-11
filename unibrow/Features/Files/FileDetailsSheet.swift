import SwiftUI
import UniformTypeIdentifiers

/// Shown when tapping a file the app can't preview: what it is, how big, and where it lives.
struct FileDetailsSheet: View {
    @Environment(\.dismiss) private var dismiss

    let item: SMBItem
    /// The server and share, e.g. "nas.local/media".
    let server: String

    @State private var copiedPath = false

    var body: some View {
        NavigationStack {
            List {
                header

                Section("Info") {
                    LabeledContent("Kind", value: kind)
                    LabeledContent("Size", value: sizeText)
                    if let modified = item.modificationDate {
                        LabeledContent("Modified", value: modified.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let created = item.creationDate {
                        LabeledContent("Created", value: created.formatted(date: .abbreviated, time: .shortened))
                    }
                }

                Section("Location") {
                    if !server.isEmpty {
                        LabeledContent("Server", value: server)
                    }
                    LabeledContent("Folder", value: folderPath)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Path")
                        Text(displayPath)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }

                Section {
                    Button {
                        UIPasteboard.general.string = fullLocation
                        copiedPath = true
                    } label: {
                        Label(copiedPath ? "Copied" : "Copy Path",
                              systemImage: copiedPath ? "checkmark" : "doc.on.doc")
                    }
                } footer: {
                    Text("Unibrow can't preview this kind of file yet.")
                }
            }
            .navigationTitle("File Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        Section {
            VStack(spacing: 12) {
                DocumentIcon(height: 84)
                    .padding(.top, 4)

                Text(item.name)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .listRowBackground(Color.clear)
    }

    // MARK: Formatting

    private var kind: String {
        let ext = (item.name as NSString).pathExtension
        guard !ext.isEmpty else { return "Document" }
        if let type = UTType(filenameExtension: ext), let description = type.localizedDescription {
            return description.prefix(1).uppercased() + description.dropFirst()
        }
        return "\(ext.uppercased()) file"
    }

    private var sizeText: String {
        guard let size = item.size else { return "Unknown" }
        let readable = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        // Show exact bytes too once the readable form rounds.
        guard size >= 1000 else { return readable }
        return "\(readable) (\(size.formatted()) bytes)"
    }

    /// The path inside the share, always starting with "/".
    private var displayPath: String {
        item.path.hasPrefix("/") ? item.path : "/" + item.path
    }

    private var folderPath: String {
        let parent = (displayPath as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    /// Server + path, e.g. "smb://nas.local/media/Movies/file.mkv".
    private var fullLocation: String {
        server.isEmpty ? displayPath : "smb://\(server)\(displayPath)"
    }
}

#Preview {
    Color.black
        .sheet(isPresented: .constant(true)) {
            FileDetailsSheet(
                item: SMBItem(
                    id: "Infuse/Place videos here",
                    name: "Place videos here",
                    path: "Infuse/Place videos here",
                    isDirectory: false,
                    size: 0,
                    modificationDate: .now
                ),
                server: "nas.local/media"
            )
        }
}
