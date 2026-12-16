import SwiftUI

/// Shown over the folder while a file downloads to open in Quick Look: its
/// name, how far along it is, and Cancel. Covers the folder so another file
/// can't be tapped meanwhile.
struct FilePreviewProgressView: View {
    @ObservedObject var download: FilePreviewDownload
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { }

            VStack(spacing: 14) {
                DocumentIcon(height: 44, fileName: download.item.name)

                Text(download.item.name)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)

                if let progress = download.progress {
                    ProgressView(value: progress)
                        .frame(maxWidth: 220)
                    if let size = download.item.size, size > 0 {
                        Text(sizeText(progress: progress, size: size))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView()
                }

                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
            }
            .padding(24)
            .frame(maxWidth: 300)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
            .padding(.horizontal, 16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Opening \(download.item.name)")
    }

    private func sizeText(progress: Double, size: Int64) -> String {
        let done = ByteCountFormatter.string(fromByteCount: Int64(progress * Double(size)), countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        return "\(done) of \(total)"
    }
}
