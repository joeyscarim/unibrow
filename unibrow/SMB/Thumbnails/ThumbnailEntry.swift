import Observation
import UIKit

/// One file's thumbnail state. Each tile observes only its own entry, so a
/// thumbnail arriving redraws that one tile instead of the whole folder.
@Observable
final class ThumbnailEntry: Identifiable {
    /// New for every entry, so a tile's `.task(id:)` runs again when the loader
    /// replaces its entries (after a reconnect or clearing the cache).
    let id = UUID()
    let key: String
    private let memoryCache: NSCache<NSString, UIImage>
    /// How many tiles are showing this entry right now.
    @ObservationIgnored var viewerCount = 0

    /// Set while a tile shows it. Released when no tile does, so memory stays
    /// bounded by the memory cache rather than by how far you've scrolled.
    var storedImage: UIImage?
    /// True while `storedImage` is the small preview embedded in the photo.
    var isPreview = false
    var failed = false

    init(key: String, memoryCache: NSCache<NSString, UIImage>) {
        self.key = key
        self.memoryCache = memoryCache
    }

    /// The image to show: the one set on this entry, or a full thumbnail still
    /// in the memory cache from an earlier visit.
    var image: UIImage? {
        storedImage ?? memoryCache.object(forKey: key as NSString)
    }

    /// Nothing more to load: the full thumbnail is here, or it can't be made.
    var isComplete: Bool {
        failed || (image != nil && !isPreview)
    }
}
