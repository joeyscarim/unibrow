import AppKit
import os

/// Keeps the icon chosen in Unibrow's Settings on its Dock tile while the app
/// is closed.
///
/// The Dock loads this, not the app, into a helper program of its own: at
/// login, or when Unibrow is added to the Dock. That program isn't in the
/// app's sandbox, so this does as little as it can. It draws one of the
/// pictures built into it. It opens no connections and reads no files but its
/// own, and the one thing it takes from outside is the name of an icon, which
/// is only ever looked up in the list of icons it has.
@objc(UnibrowDockTilePlugIn)
final class DockTilePlugIn: NSObject, NSDockTilePlugIn {
    private static let log = Logger(subsystem: "com.joeyscarim.unibrow", category: "DockTile")
    private static let appBundleID = "com.joeyscarim.unibrow"

    private var dockTile: NSDockTile?
    /// Whether one of the pictures here is on the tile now.
    private var isDrawing = false
    private var listeners: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    func setDockTile(_ dockTile: NSDockTile?) {
        stopListening()
        self.dockTile = dockTile
        isDrawing = false
        // Nil means Unibrow has been taken out of the Dock.
        guard dockTile != nil else { return }

        Self.log.notice("Loaded; showing \(DockIconMemory.icon.rawValue, privacy: .public)")
        show(DockIconMemory.icon)
        listen()
        // Unibrow may be open already, with a choice this hasn't heard of.
        DistributedNotificationCenter.default().postNotificationName(
            DockIconMessages.asked, object: nil, userInfo: nil, deliverImmediately: true
        )
    }

    private func listen() {
        // The app saying which icon was chosen.
        let apps = DistributedNotificationCenter.default()
        let chosen = apps.addObserver(forName: DockIconMessages.chosen, object: nil, queue: .main) { [weak self] note in
            let name = note.object as? String
            MainActor.assumeIsolated { self?.choose(named: name) }
        }
        listeners.append((apps, chosen))

        // The app quitting: the Dock goes back to drawing the tile from here.
        let workspace = NSWorkspace.shared.notificationCenter
        let quit = workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let quitter = app?.bundleIdentifier
            MainActor.assumeIsolated {
                guard quitter == Self.appBundleID else { return }
                self?.show(DockIconMemory.icon)
            }
        }
        listeners.append((workspace, quit))
    }

    private func stopListening() {
        for listener in listeners {
            listener.center.removeObserver(listener.token)
        }
        listeners = []
    }

    /// Anything that isn't the name of an icon here is ignored.
    private func choose(named name: String?) {
        guard let name, let icon = MacAppIcon(rawValue: name) else { return }
        guard icon != DockIconMemory.icon else { return show(icon) }
        Self.log.notice("Showing \(icon.rawValue, privacy: .public)")
        DockIconMemory.icon = icon
        show(icon)
    }

    private func show(_ icon: MacAppIcon) {
        guard let dockTile else { return }
        if let image = icon.image(in: Bundle(for: DockTilePlugIn.self)) {
            let view = NSImageView(frame: NSRect(origin: .zero, size: dockTile.size))
            view.image = image
            view.imageScaling = .scaleProportionallyUpOrDown
            dockTile.contentView = view
            isDrawing = true
            dockTile.display()
        } else if isDrawing {
            // Back to the app's own icon: hand the tile back to the Dock.
            dockTile.contentView = nil
            isDrawing = false
            dockTile.display()
        }
        // Otherwise the Dock is drawing the app's own icon already, and the
        // tile is left exactly as it is.
    }
}

/// The chosen icon, remembered here so it's still known after a restart with
/// the app closed. The app's own settings are inside its sandbox, where this
/// can't look, so the name is kept in a settings file of this plug-in's own.
private enum DockIconMemory {
    private static let key = "icon"
    private static var store: UserDefaults? { UserDefaults(suiteName: "com.joeyscarim.unibrow.DockTile") }

    static var icon: MacAppIcon {
        get { store?.string(forKey: key).flatMap(MacAppIcon.init(rawValue:)) ?? .standard }
        set {
            if newValue == .standard {
                store?.removeObject(forKey: key)
            } else {
                store?.set(newValue.rawValue, forKey: key)
            }
        }
    }
}
