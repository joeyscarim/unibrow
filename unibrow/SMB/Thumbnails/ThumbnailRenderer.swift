import AVFoundation
import ImageIO
import UIKit

/// The CPU and disk side of thumbnails: decoding, downsampling, frame grabs and
/// the encrypted disk cache. Everything here runs off the main thread, and
/// every image it returns is already decoded so drawing it doesn't stall scrolling.
nonisolated enum ThumbnailRenderer {
    /// Longest side of a cached thumbnail, in pixels. Big enough to stay sharp in the
    /// 3-across gallery on a 3x screen (tiles are ~400px and center-cropped).
    /// Changing this should also change the version in `ThumbnailLoader.cacheKey`.
    static let maxPixelSize = 480

    // MARK: - Disk cache

    static func readFromDisk(at url: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }

            let image: UIImage?
            if let decrypted = try? ProtectedFileStorage.readEncryptedThumbnail(from: url) {
                image = UIImage(data: decrypted)
            } else {
                // Legacy unencrypted JPEG cache entries.
                image = UIImage(contentsOfFile: url.path)
            }

            return image.map(decoded)
        }.value
    }

    // MARK: - Photos

    /// The small preview many JPEGs carry in their EXIF header, if `data` (the
    /// start of the file) contains one, drawn upright.
    static func embeddedPreview(from data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let exif = ExifThumbnail.extract(from: data),
                  let preview = UIImage(data: exif.jpegData)?.cgImage
            else {
                return nil
            }

            let oriented = UIImage(
                cgImage: preview,
                scale: 1,
                orientation: uiOrientation(exifOrientation: exif.orientation)
            )

            // Draw it rotated into a plain bitmap, which also decodes it now.
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: oriented.size, format: format).image { _ in
                oriented.draw(at: .zero)
            }
        }.value
    }

    private static func uiOrientation(exifOrientation: Int) -> UIImage.Orientation {
        switch exifOrientation {
        case 2: .upMirrored
        case 3: .down
        case 4: .downMirrored
        case 5: .leftMirrored
        case 6: .right
        case 7: .rightMirrored
        case 8: .left
        default: .up
        }
    }

    /// Downsamples a whole image file and writes the result to the disk cache.
    static func makeImageThumbnail(from data: Data, cacheURL: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            if data.prefix(8) == pngSignature, !isCompletePNG(data) {
                return nil
            }

            let sourceOptions = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ] as CFDictionary

            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
                  CGImageSourceGetCount(source) > 0
            else {
                return nil
            }

            let thumbnailOptions = [
                // Always render from the full image: the preview many photos embed
                // is ~160px, too small for the gallery.
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ] as CFDictionary

            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else {
                return nil
            }

            let image = UIImage(cgImage: cgImage)

            // Keep transparency (e.g. the shadow around macOS window screenshots):
            // JPEG has no alpha channel and would flatten it to a solid color.
            let encoded = hasAlpha(cgImage)
                ? image.pngData()
                : image.jpegData(compressionQuality: 0.8)
            if let encoded {
                try? ProtectedFileStorage.writeEncryptedThumbnail(encoded, to: cacheURL)
            }

            return decoded(image)
        }.value
    }

    static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    static func isCompletePNG(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        guard data.prefix(8) == pngSignature else { return true }

        let iendTrailer = Data([0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
        return data.suffix(12) == iendTrailer
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            true
        default:
            false
        }
    }

    // MARK: - Videos

    /// Grabs a frame about a second in, reading only the bytes AVFoundation asks
    /// for, and writes it to the disk cache.
    static func makeVideoThumbnail(
        fileSystem: any RemoteFileSystem,
        path: String,
        fileSize: Int64,
        cacheURL: URL
    ) async throws -> UIImage {
        let loader = RemoteAssetResourceLoader(fileName: path, fileSize: fileSize, configuration: .thumbnail) { range in
            try await fileSystem.read(path, range: range)
        }
        defer { loader.invalidate() }

        let asset = loader.makeAsset()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)

        let cgImage: CGImage = try await withTaskCancellationHandler {
            do {
                return try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
            } catch {
                // Clips shorter than a second: take the first frame instead.
                try Task.checkCancellation()
                return try await generator.image(at: .zero).image
            }
        } onCancel: {
            generator.cancelAllCGImageGeneration()
            loader.invalidate()
        }

        return await cacheImage(cgImage, at: cacheURL)
    }

    /// Writes a video frame (or a ready-made thumbnail) to the disk cache and
    /// returns it decoded.
    static func cacheImage(_ cgImage: CGImage, at cacheURL: URL) async -> UIImage {
        await Task.detached(priority: .userInitiated) {
            let image = UIImage(cgImage: cgImage)
            if let jpegData = image.jpegData(compressionQuality: 0.8) {
                try? ProtectedFileStorage.writeEncryptedThumbnail(jpegData, to: cacheURL)
            }
            return decoded(image)
        }.value
    }

    // MARK: - Helpers

    /// Decodes now, on this background thread, instead of on the main thread the
    /// first time the image is drawn.
    private static func decoded(_ image: UIImage) -> UIImage {
        image.preparingForDisplay() ?? image
    }
}
