import AppKit
import Combine

/// The icon picked in Settings → App Icon.
///
/// While the app is open it draws the icon on its own Dock tile. The Dock
/// tile plug-in (`unibrowDockTile`) keeps it there once the app has quit, so
/// each change is passed on to it. Finder and Spotlight read the icon from the
/// app itself, which only a new build can change, so they show the app's own.
@MainActor
final class DockIconController: ObservableObject {
    private static let defaultsKey = "macAppIcon"

    @Published var icon: MacAppIcon {
        didSet {
            guard icon != oldValue else { return }
            if icon == .standard {
                UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
            } else {
                UserDefaults.standard.set(icon.rawValue, forKey: Self.defaultsKey)
            }
            apply()
        }
    }

    private var listener: NSObjectProtocol?

    init() {
        icon = UserDefaults.standard.string(forKey: Self.defaultsKey).flatMap(MacAppIcon.init(rawValue:)) ?? .standard
    }

    /// Puts the chosen icon on the Dock tile, and answers the plug-in when the
    /// Dock loads it while the app is open.
    func start() {
        apply()
        guard listener == nil else { return }
        listener = DistributedNotificationCenter.default().addObserver(
            forName: DockIconMessages.asked, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tellTheDock() }
        }
    }

    /// The picture for an icon, to show in Settings.
    func picture(of icon: MacAppIcon) -> NSImage {
        icon.image(in: .main) ?? NSImage(named: "AppIcon") ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }

    private func apply() {
        // Nil puts the app's own icon back.
        NSApp.applicationIconImage = icon.image(in: .main)
        tellTheDock()
    }

    /// A sandboxed app may post a notification like this as long as it
    /// carries nothing but a name and a string.
    private func tellTheDock() {
        DistributedNotificationCenter.default().postNotificationName(
            DockIconMessages.chosen, object: icon.rawValue, userInfo: nil, deliverImmediately: true
        )
    }
}
