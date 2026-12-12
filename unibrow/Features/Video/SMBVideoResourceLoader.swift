import Foundation
import AVFoundation
import UniformTypeIdentifiers
import AMSMB2

/// Lets Apple's player stream a video straight off the SMB share.
///
/// The asset gets a made-up `unibrow-smb://` URL, so AVFoundation asks this
/// loader for each byte range it wants; the loader reads that range over the
/// app's SMB connection (same login and encryption setting as browsing) and
/// hands the bytes back. Nothing is written to disk.
nonisolated final class SMBVideoResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let scheme = "unibrow-smb"
    /// Bytes per SMB read. Data is handed to the player after each one, so
    /// playback can start before a large request finishes.
    private static let chunkSize: Int64 = 1024 * 1024

    let queue = DispatchQueue(label: "unibrow.video-resource-loader")

    private let client: SMB2Manager
    private let path: String
    private let fileSize: Int64
    private let contentType: String
    /// In-flight reads by request. Only touched on `queue`.
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(client: SMB2Manager, path: String, fileSize: Int64) {
        self.client = client
        self.path = path
        self.fileSize = fileSize
        let ext = (path as NSString).pathExtension
        self.contentType = UTType(filenameExtension: ext)?.identifier ?? UTType.mpeg4Movie.identifier
        super.init()
    }

    /// An asset that loads through this loader. Keep the loader alive for as
    /// long as the asset plays; AVFoundation only holds it weakly.
    func makeAsset() -> AVURLAsset {
        let ext = (path as NSString).pathExtension
        let url = URL(string: "\(Self.scheme)://video/\(UUID().uuidString).\(ext.isEmpty ? "mp4" : ext)")!
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func cancelAll() {
        queue.async {
            self.tasks.values.forEach { $0.cancel() }
            self.tasks.removeAll()
        }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = fileSize
            info.isByteRangeAccessSupported = true
        }

        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }

        let start = dataRequest.currentOffset
        let end = dataRequest.requestsAllDataToEndOfResource
            ? fileSize
            : min(dataRequest.requestedOffset + Int64(dataRequest.requestedLength), fileSize)

        let id = ObjectIdentifier(loadingRequest)
        let request = loadingRequest
        let client = client
        let path = path
        let queue = queue

        tasks[id] = Task.detached(priority: .userInitiated) { [weak self] in
            var offset = start
            var failure: Error?

            do {
                while offset < end {
                    try Task.checkCancellation()
                    let upper = min(offset + Self.chunkSize, end)
                    let data = try await client.contents(atPath: path, range: offset..<upper)
                    guard !data.isEmpty else { break } // file is shorter than expected
                    try Task.checkCancellation()
                    queue.sync {
                        if !request.isCancelled { request.dataRequest?.respond(with: data) }
                    }
                    offset += Int64(data.count)
                }
            } catch is CancellationError {
                return
            } catch {
                failure = error
            }

            queue.async {
                self?.tasks[id] = nil
                guard !request.isCancelled, !request.isFinished else { return }
                if let failure {
                    request.finishLoading(with: failure)
                } else {
                    request.finishLoading()
                }
            }
        }

        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }
}
