import AppKit

/// Folders in the app's own temporary space for copies it makes of files on
/// a server: for Quick Look, for editing in another app, and for drags to
/// Finder on their way to where they were dropped.
///
/// Each launch has a folder of its own, so two copies of the app running at
/// once (the installed one and a new build, say) never delete each other's.
nonisolated enum TemporaryFiles {
    private static let prefix = "Unibrow-"

    /// This launch's folder.
    static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)

    static var previews: URL { root.appendingPathComponent("Previews", isDirectory: true) }
    static var editing: URL { root.appendingPathComponent("Editing", isDirectory: true) }
    static var drags: URL { root.appendingPathComponent("Drags", isDirectory: true) }
    /// The made-up machines' files, in demo mode.
    static var demo: URL { root.appendingPathComponent("Demo", isDirectory: true) }

    /// A new, empty folder under `parent`.
    static func makeFolder(under parent: URL) throws -> URL {
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Deletes a copy with the folder made for it, and only ever when that
    /// folder is directly under `parent`.
    static func removeCopy(at file: URL, under parent: URL) {
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Deletes what earlier launches left behind, after a crash say. Not
    /// while another copy of the app is running: they'd be its files.
    @MainActor
    static func removeLeftovers() {
        let identifier = Bundle.main.bundleIdentifier ?? ""
        let me = ProcessInfo.processInfo.processIdentifier
        let anotherIsRunning = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains { $0.processIdentifier != me }
        guard !anotherIsRunning else { return }

        let space = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: space.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name != root.lastPathComponent {
            try? FileManager.default.removeItem(at: space.appendingPathComponent(name, isDirectory: true))
        }
    }

    /// Deletes this launch's folder, on the way out.
    static func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }
}
