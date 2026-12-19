import Foundation

/// A temporary folder for one test, removed when the test lets go of it.
nonisolated final class TestFolder: @unchecked Sendable {
    let url: URL

    init(_ label: String = "test") throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("unibrow-tests", isDirectory: true)
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    var fileSystem: LocalFileSystem { LocalFileSystem(rootURL: url) }

    func url(_ path: String) -> URL {
        path.split(separator: "/").reduce(url) { $0.appendingPathComponent(String($1)) }
    }

    @discardableResult
    func write(_ path: String, _ contents: Data) throws -> URL {
        let fileURL = url(path)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: fileURL)
        return fileURL
    }

    @discardableResult
    func write(_ path: String, _ text: String) throws -> URL {
        try write(path, Data(text.utf8))
    }

    func makeFolder(_ path: String) throws {
        try FileManager.default.createDirectory(at: url(path), withIntermediateDirectories: true)
    }

    func link(_ path: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: url(path).path, withDestinationPath: target)
    }

    func exists(_ path: String) -> Bool {
        (try? url(path).checkResourceIsReachable()) ?? false
    }

    func data(_ path: String) throws -> Data {
        try Data(contentsOf: url(path))
    }

    func text(_ path: String) throws -> String {
        String(decoding: try data(path), as: UTF8.self)
    }

    /// Every file and folder inside, as paths from the top, sorted. Hidden ones too.
    func tree() -> [String] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: url.path)) ?? []
        return paths.map { "/" + $0 }.sorted()
    }

    /// Random bytes, so a piece written at the wrong offset shows.
    static func bytes(_ count: Int, seed: UInt64 = 1) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress { arc4random_buf(base, count) }
        }
        return data
    }
}

/// Waits for `condition`, checking often, for up to `timeout`.
nonisolated func eventually(within timeout: Duration = .seconds(10), _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// An entry as a listing would give it, for a path that exists.
nonisolated func entry(_ path: String, on fileSystem: any RemoteFileSystem) async throws -> RemoteFileEntry {
    guard let found = try await fileSystem.entry(at: path) else {
        throw CopyError.sourceMissing(path)
    }
    return found
}

/// Copies `path` on `source` to `destinationPath` on `destination`, the way a
/// transfer does, and returns the final counts.
@discardableResult
nonisolated func copy(
    _ path: String,
    from source: any RemoteFileSystem,
    to destination: any RemoteFileSystem,
    at destinationPath: String,
    replace: Bool = false,
    progress: TransferProgress = TransferProgress()
) async throws -> TransferProgress.Snapshot {
    let sourceEntry = try await entry(path, on: source)
    try await CopyEngine.run(
        CopyEngine.Request(
            source: source,
            sourceEntry: sourceEntry,
            destination: destination,
            destinationPath: destinationPath,
            replaceExisting: replace
        ),
        progress: progress
    )
    return progress.snapshot
}
