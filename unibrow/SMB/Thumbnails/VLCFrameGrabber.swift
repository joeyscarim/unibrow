import CoreGraphics
import Foundation
import VLCKit

/// Grabs one frame from a video with VLC, for formats AVFoundation can't read
/// (WebM, MKV, AVI, …). The video streams off the share through the same
/// `RemoteFileInputStream` playback uses, with small reads and no read-ahead.
///
/// VLC stretches the frame to whatever box it's asked for, so the video is
/// parsed first to learn its shape, and the box is sized to match.
@MainActor
final class VLCFrameGrabber: NSObject, VLCMediaThumbnailerDelegate, VLCMediaDelegate {
    private var parseContinuation: CheckedContinuation<Void, Never>?
    private var parsingMedia: VLCMedia?
    private var frameContinuation: CheckedContinuation<CGImage, Error>?
    private var thumbnailer: VLCMediaThumbnailer?

    /// A frame about a second in, fitted within `maxPixelSize` on its longest side.
    static func frame(
        fileSystem: any RemoteFileSystem,
        path: String,
        fileSize: Int64,
        maxPixelSize: Int
    ) async throws -> CGImage {
        // VLC closes a stream when it's done with it, and a closed stream can't
        // reopen, so parsing and the frame grab each get their own. They share
        // fetched chunks, so the grab doesn't re-read what parsing already did.
        let chunks = SharedChunks()
        func makeMedia() throws -> VLCMedia {
            let stream = RemoteFileInputStream(
                fileSystem: fileSystem,
                path: path,
                fileSize: fileSize,
                chunkSize: 512 * 1024,
                readAheadChunks: 0,
                sharedChunks: chunks
            )
            guard let media = VLCMedia(stream: stream) else { throw VLCFrameGrabberError() }
            return media
        }

        let grabber = VLCFrameGrabber()
        let size = await grabber.displaySize(of: try makeMedia())
        try Task.checkCancellation()

        let box = fittingBox(for: size, maxPixelSize: maxPixelSize)
        return try await grabber.grab(from: try makeMedia(), width: box.width, height: box.height)
    }

    /// The longest side becomes `maxPixelSize`. Square if the shape is unknown.
    private static func fittingBox(for size: CGSize?, maxPixelSize: Int) -> (width: Int, height: Int) {
        guard let size, size.width > 0, size.height > 0 else {
            return (maxPixelSize, maxPixelSize)
        }
        let scale = Double(maxPixelSize) / max(size.width, size.height)
        return (max(1, Int((size.width * scale).rounded())), max(1, Int((size.height * scale).rounded())))
    }

    // MARK: - Parsing

    /// The first video track's shape as shown: pixel aspect ratio and rotation applied.
    private func displaySize(of media: VLCMedia) async -> CGSize? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                parseContinuation = continuation
                parsingMedia = media
                media.delegate = self
                if VLCMediaParser.shared().queue(media, options: .parse) != 0 {
                    finishParsing()
                }
            }
        } onCancel: {
            Task { @MainActor in
                if let media = self.parsingMedia {
                    VLCMediaParser.shared().cancelParsing(for: media)
                }
                self.finishParsing()
            }
        }

        defer { parsingMedia = nil }
        guard let video = media.tracksInformation.lazy.compactMap(\.video).first,
              video.width > 0, video.height > 0
        else {
            return nil
        }

        var width = Double(video.width)
        let height = Double(video.height)
        if video.sourceAspectRatio > 0, video.sourceAspectRatioDenominator > 0 {
            width *= Double(video.sourceAspectRatio) / Double(video.sourceAspectRatioDenominator)
        }

        switch video.orientation {
        case .leftTop, .leftBottom, .rightTop, .rightBottom:
            return CGSize(width: height, height: width)
        default:
            return CGSize(width: width, height: height)
        }
    }

    private func finishParsing() {
        parseContinuation?.resume()
        parseContinuation = nil
    }

    nonisolated func mediaDidFinishParsing(_ aMedia: VLCMedia) {
        Task { @MainActor in self.finishParsing() }
    }

    // MARK: - Frame

    private func grab(from media: VLCMedia, width: Int, height: Int) async throws -> CGImage {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                frameContinuation = continuation

                let thumbnailer = VLCMediaThumbnailer(media: media, andDelegate: self)
                thumbnailer.thumbnailWidth = CGFloat(width)
                thumbnailer.thumbnailHeight = CGFloat(height)
                thumbnailer.cropsToFit = false
                // Near the start, so only the first part of the file is read.
                thumbnailer.snapshotTime = VLCTime(int: 1000)
                self.thumbnailer = thumbnailer
                thumbnailer.fetchThumbnail()
            }
        } onCancel: {
            Task { @MainActor in
                self.thumbnailer?.cancel()
                self.finishFrame(.failure(CancellationError()))
            }
        }
    }

    private func finishFrame(_ result: Result<CGImage, Error>) {
        frameContinuation?.resume(with: result)
        frameContinuation = nil
        thumbnailer = nil
    }

    nonisolated func mediaThumbnailerDidTimeOut(_ mediaThumbnailer: VLCMediaThumbnailer) {
        Task { @MainActor in self.finishFrame(.failure(VLCFrameGrabberError())) }
    }

    nonisolated func mediaThumbnailer(_ mediaThumbnailer: VLCMediaThumbnailer, didFinishThumbnail thumbnail: CGImage) {
        Task { @MainActor in self.finishFrame(.success(thumbnail)) }
    }
}

/// VLC couldn't open the video or get a frame out of it.
nonisolated struct VLCFrameGrabberError: Error {}
