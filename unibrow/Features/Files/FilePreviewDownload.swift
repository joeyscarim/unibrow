import Combine
import Foundation

/// Downloads a file for Quick Look, with progress, into a new protected folder.
@MainActor
final class FilePreviewDownload: ObservableObject {
    enum Failure: LocalizedError {
        case notEnoughSpace(needed: Int64)
        case notText

        var errorDescription: String? {
            switch self {
            case .notEnoughSpace(let needed):
                "There isn't enough free space on this iPhone to open this file (\(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)))."
            case .notText:
                "Unibrow can't preview this kind of file."
            }
        }
    }

    let item: SMBItem
    /// 0…1, or nil while the size isn't known.
    @Published private(set) var progress: Double?

    private static let chunkSize: Int64 = 1024 * 1024

    init(item: SMBItem) {
        self.item = item
    }

    /// Downloads the file and returns where it is. Throws `Failure.notText` for
    /// a file with no known type that turns out not to be text.
    func run(kind: FilePreview.Kind, store: SMBStore) async throws -> URL {
        let size: Int64
        if let known = item.size {
            size = known
        } else {
            size = try await store.fileSize(of: item)
        }

        var asText = kind == .text
        if kind == .sniff {
            guard size <= FilePreview.maxSniffedSize else { throw Failure.notText }
            let start = try await store.readFile(item, range: 0..<min(size, 4096))
            guard FilePreview.looksLikeText(start) else { throw Failure.notText }
            asText = true
        }

        try checkFreeSpace(for: size)

        let folder = FilePreview.rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        let fileURL = folder.appendingPathComponent(FilePreview.safeFileName(item.name, asText: asText))

        do {
            guard FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: protection) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }

            progress = size > 0 ? 0 : nil
            var offset: Int64 = 0
            while offset < size {
                try Task.checkCancellation()
                let end = min(offset + Self.chunkSize, size)
                let data = try await store.readFile(item, range: offset..<end)
                if data.isEmpty { break }
                try handle.write(contentsOf: data)
                offset += Int64(data.count)
                progress = Double(offset) / Double(size)
            }
            try Task.checkCancellation()
            return fileURL
        } catch {
            FilePreview.remove(fileURL)
            throw error
        }
    }

    private func checkFreeSpace(for size: Int64) throws {
        let values = try? FilePreview.rootDirectory.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        // Keep 200 MB spare so opening a file never fills the phone.
        if let available = values?.volumeAvailableCapacityForImportantUsage,
           size + 200 * 1024 * 1024 > available {
            throw Failure.notEnoughSpace(needed: size)
        }
    }
}
