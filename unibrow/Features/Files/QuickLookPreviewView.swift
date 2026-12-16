import SwiftUI
import QuickLook

/// A file downloaded for Quick Look: where it is and the name to show.
struct PreviewFile: Identifiable, Equatable {
    let url: URL
    /// The file's own name, even when it was saved with ".txt" on the end.
    let title: String

    var id: URL { url }
}

/// Quick Look in our own full-screen view, with a close button and the file's
/// name, but without Quick Look's share button: files from your machines only
/// leave the phone through Copy To. Apple's preview is embedded as a child,
/// so none of its own bar buttons (share, markup) are shown.
struct QuickLookPreviewView: View {
    let file: PreviewFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EmbeddedQuickLook(file: file)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(file.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) {
                            dismiss()
                        }
                    }
                }
        }
    }
}

private struct EmbeddedQuickLook: UIViewControllerRepresentable {
    let file: PreviewFile

    func makeCoordinator() -> Coordinator {
        Coordinator(file: file)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        // A plain container, so Quick Look's bar buttons have nowhere to show.
        let container = UIViewController()
        let preview = QLPreviewController()
        preview.dataSource = context.coordinator

        container.addChild(preview)
        preview.view.translatesAutoresizingMaskIntoConstraints = false
        container.view.addSubview(preview.view)
        NSLayoutConstraint.activate([
            preview.view.topAnchor.constraint(equalTo: container.view.topAnchor),
            preview.view.bottomAnchor.constraint(equalTo: container.view.bottomAnchor),
            preview.view.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
            preview.view.trailingAnchor.constraint(equalTo: container.view.trailingAnchor),
        ])
        preview.didMove(toParent: container)
        return container
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let item: Item

        init(file: PreviewFile) {
            item = Item(url: file.url, title: file.title)
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            item
        }
    }

    final class Item: NSObject, QLPreviewItem {
        let previewItemURL: URL?
        let previewItemTitle: String?

        init(url: URL, title: String) {
            previewItemURL = url
            previewItemTitle = title
        }
    }
}
