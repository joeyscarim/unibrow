import AppKit
import Foundation

/// Scripts of yours that menu bar items run on this Mac.
///
/// They live in the folder macOS keeps for this app's scripts
/// (`~/Library/Application Scripts/…`). The app can list and run what's
/// there but can't write to it, so only you decide what's in it. They run
/// outside the app's sandbox, as you, which is what lets one use `sudo`; a
/// command the app ran itself couldn't (the sandbox won't start `sudo`).
///
/// A script runs without a terminal, so `sudo` in one can't ask for a
/// password: it needs a rule in `/etc/sudoers.d` that lets the command run
/// without one. Its `PATH` is the one the app was opened with, which from
/// Finder or the Dock is only the system's folders.
nonisolated enum MenuBarScripts {
    /// How a run went.
    struct Outcome: Sendable {
        /// nil when it couldn't be run at all.
        var exitCode: Int?
        /// What it printed, to standard output and standard error, the end of it.
        var output: String
        /// Why it failed, when there's more to say than its output.
        var problem: String?

        var succeeded: Bool { exitCode == 0 }
    }

    /// Kept of a script's output, from the end.
    private static let maxOutput = 64 * 1024

    /// The folder, or nil if macOS gives none.
    static var folder: URL? {
        try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
    }

    /// The scripts in the folder, by name, as Finder sorts them.
    static func names() -> [String] {
        guard let folder,
              let contents = try? FileManager.default.contentsOfDirectory(
                  at: folder,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              )
        else { return [] }
        return contents
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Whether the folder is there. The app can't make it: you do, once.
    static var folderExists: Bool {
        folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// The line to type in Terminal to make the folder.
    static var makeFolderCommand: String {
        "mkdir -p \"$HOME/Library/Application Scripts/\(folder?.lastPathComponent ?? "com.joeyscarim.unibrow")\""
    }

    /// Shows the folder in Finder, or, when it isn't there yet, how to make it.
    @MainActor
    static func showFolder() {
        guard let folder else { return }
        if folderExists {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
            return
        }
        let alert = NSAlert()
        alert.messageText = "Make the Scripts Folder First"
        alert.informativeText = "Unibrow can run the scripts in this folder, but it can't make the folder or put anything in it. To make it, run this in Terminal:\n\n\(makeFolderCommand)"
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(makeFolderCommand, forType: .string)
        }
    }

    /// Runs a script in the folder with these arguments.
    static func run(_ name: String, arguments: [String]) async -> Outcome {
        // A name from the list never has a slash; one saved by hand might.
        guard let folder, !name.isEmpty, !name.contains("/") else {
            return Outcome(exitCode: nil, output: "", problem: "There's no script called “\(name)”.")
        }
        let url = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return Outcome(exitCode: nil, output: "", problem: "“\(name)” isn't in the scripts folder any more.")
        }
        let task: NSUserUnixTask
        do {
            task = try NSUserUnixTask(url: url)
        } catch {
            // What macOS says of a file that isn't executable.
            let code = (error as NSError).code
            let problem = code == NSFileReadCorruptFileError
                ? "“\(name)” can't be run. Make it executable (chmod +x) and start it with a line like #!/bin/sh."
                : error.localizedDescription
            return Outcome(exitCode: nil, output: "", problem: problem)
        }

        let pipe = Pipe()
        let collected = Collected(limit: maxOutput)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            collected.append(handle.availableData)
        }
        task.standardOutput = pipe.fileHandleForWriting
        task.standardError = pipe.fileHandleForWriting
        // Nothing to read. (Not `FileHandle.nullDevice`: macOS hands these
        // to the script over XPC, and that one can't be sent, which throws.)
        task.standardInput = FileHandle(forReadingAtPath: "/dev/null")

        let failure: String? = await withCheckedContinuation { continuation in
            task.execute(withArguments: arguments) { error in
                continuation.resume(returning: error?.localizedDescription)
            }
        }
        // The last of what it printed may still be on its way.
        try? await Task.sleep(for: .milliseconds(100))
        pipe.fileHandleForReading.readabilityHandler = nil
        try? pipe.fileHandleForWriting.close()
        guard let failure else {
            return Outcome(exitCode: 0, output: collected.text, problem: nil)
        }
        // macOS says "Script task exited with status 3" of a script that
        // ended badly, and something else of one that couldn't start.
        if let match = failure.firstMatch(of: /exited with status (\d+)/), let code = Int(match.1) {
            return Outcome(exitCode: code, output: collected.text, problem: "It ended with exit code \(code).")
        }
        return Outcome(exitCode: nil, output: collected.text, problem: failure)
    }

    /// Output gathered as it arrives, from whichever thread it arrives on.
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let limit: Int

        init(limit: Int) {
            self.limit = limit
        }

        func append(_ more: Data) {
            guard !more.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            data.append(more)
            if data.count > limit { data.removeFirst(data.count - limit) }
        }

        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
