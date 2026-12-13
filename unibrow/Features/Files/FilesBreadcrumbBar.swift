import SwiftUI

extension EnvironmentValues {
    /// Name of the open connection, shown as the first breadcrumb.
    @Entry var filesRootTitle: String = ""
    /// Where the open place starts: "/" for a share, e.g. "/home/joey" for an
    /// SFTP home folder. Breadcrumbs count folders from here.
    @Entry var filesRootPath: String = "/"
    /// Pops the Files stack back to a folder depth (0 = the share's top level).
    @Entry var filesNavigateToDepth: ((Int) -> Void)? = nil
    /// Pushes folders onto the Files stack, to open a favorite inside a place.
    @Entry var filesOpenFolders: (([SMBDirectoryDestination]) -> Void)? = nil
}

/// Shows where you are in the share, e.g. "Macbook › Downloads › wallpaper".
/// Tap an earlier crumb to jump back to that folder.
struct FilesBreadcrumbBar: View {
    @Environment(\.filesRootTitle) private var rootTitle
    @Environment(\.filesNavigateToDepth) private var navigateToDepth
    @Environment(\.filesRootPath) private var rootPath

    let path: String

    private var crumbs: [String] {
        [rootTitle] + Self.components(of: path, under: rootPath)
    }

    /// The folders from `root` down to `path`, e.g. ["Movies", "2024"].
    static func components(of path: String, under root: String) -> [String] {
        let pathParts = path.split(separator: "/").map(String.init)
        let rootParts = root.split(separator: "/").map(String.init)
        guard pathParts.starts(with: rootParts) else { return pathParts }
        return Array(pathParts.dropFirst(rootParts.count))
    }

    var body: some View {
        let crumbs = crumbs

        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { depth, name in
                        if depth > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }

                        let isCurrent = depth == crumbs.count - 1
                        Button {
                            navigateToDepth?(depth)
                        } label: {
                            HStack(spacing: 4) {
                                if depth == 0 {
                                    Image(systemName: "externaldrive.fill")
                                        .font(.caption)
                                }
                                Text(name)
                                    .lineLimit(1)
                            }
                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isCurrent)
                        .id(depth)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onAppear {
                // Crumbs sit on the left; a path too long to fit scrolls just far
                // enough to show the current folder.
                proxy.scrollTo(crumbs.count - 1, anchor: .trailing)
            }
        }
    }
}
