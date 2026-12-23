import AppKit
import Combine
import ServiceManagement

/// Where Unibrow shows itself: in the Dock, in the menu bar, or both.
///
/// With the menu bar only, the Dock icon still comes back while a window is
/// open: an app without one has no menus at the top of the screen either,
/// so the Terminal menu's keys, View → as Icons and ⌘-Tab wouldn't work.
/// It goes again when the last window closes.
@MainActor
final class AppPresence: ObservableObject {
    enum ShowIn: String, CaseIterable, Identifiable {
        case dock, menuBar, both

        var id: String { rawValue }

        var title: String {
            switch self {
            case .dock: "Dock"
            case .menuBar: "Menu Bar"
            case .both: "Dock and Menu Bar"
            }
        }
    }

    static let showInKey = "mac_show_in"

    @Published var showIn: ShowIn {
        didSet {
            defaults.set(showIn.rawValue, forKey: Self.showInKey)
            update()
        }
    }

    private let defaults: UserDefaults
    private var observations: Set<AnyCancellable> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showIn = defaults.string(forKey: Self.showInKey).flatMap(ShowIn.init) ?? .dock
    }

    var showsMenuBarIcon: Bool { showIn != .dock }

    /// Starts following windows as they open and close.
    func start() {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didDeminiaturizeNotification] {
            center.publisher(for: name)
                .sink { [weak self] _ in self?.update() }
                .store(in: &observations)
        }
        center.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] notification in
                // Still on screen as it says so.
                self?.update(closing: notification.object as? NSWindow)
            }
            .store(in: &observations)
        update()
    }

    /// Called before the menu bar opens a window: the Dock icon (and with it
    /// the menus) are back by the time it's up, and the app is in front.
    func showingWindow() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate()
    }

    private func update(closing: NSWindow? = nil) {
        let wantsDock = showIn != .menuBar || hasWindows(besides: closing)
        let policy: NSApplication.ActivationPolicy = wantsDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
    }

    /// Whether any of the app's own windows is open, counting ones in the
    /// Dock. The menu bar's icon is a window too, without a title bar.
    private func hasWindows(besides closing: NSWindow?) -> Bool {
        NSApp.windows.contains { window in
            window !== closing
                && (window.isVisible || window.isMiniaturized)
                && window.styleMask.contains(.titled)
                && !(window is NSPanel)
        }
    }

    // MARK: Open at login

    /// Whether Unibrow opens when you log in, through the Mac's own list in
    /// System Settings → General → Login Items.
    var opensAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Whether macOS is waiting for a yes in System Settings.
    var openAtLoginNeedsApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// Turns opening at login on or off. Returns why it couldn't, if it couldn't.
    func setOpensAtLogin(_ on: Bool) -> String? {
        objectWillChange.send()
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
