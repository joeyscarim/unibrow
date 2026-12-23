import AppKit
import SwiftUI

/// Asks for a browser window that opens as a tab of the one in front, and
/// what it starts by showing.
struct BrowserTab: Codable, Hashable {
    enum Opening: Codable, Hashable {
        /// A row of the sidebar: a place, a favorite or a machine's terminal.
        case item(SidebarItem)
        /// A folder in a place.
        case location(BrowserModel.Location)
        /// A new shell, which may start with something (see `AppModel.leave`).
        case terminal(TerminalRequest)
        /// A shell that's already open, moving here from a pane under another
        /// tab's files (see `AppModel.handOver`).
        case moved(TerminalRequest)
    }

    /// nil starts with nothing chosen.
    var opening: Opening?
    /// Each has a number of its own, so asking twice opens two.
    var id = UUID()
}

/// Opening browser windows as tabs. A tab is a browser window like any other,
/// with a sidebar of its own and one thing showing: a folder or a terminal.
@MainActor
enum BrowserTabs {
    /// The window group for tabs. They aren't opened again at the next
    /// launch, since a terminal's connection isn't there to come back to.
    static let windowID = "tab"
    /// Every browser window has it, so they can be tabs of one another and
    /// Window → Merge All Windows puts them together.
    static let tabbingIdentifier = "unibrow-browser"

    /// The window each tab on its way joins, by the tab's number.
    private static var hosts: [UUID: Weak] = [:]

    private struct Weak {
        weak var window: NSWindow?
    }

    /// Opens a tab next to the browser window in front, or a window of its
    /// own when there's none.
    static func open(_ opening: BrowserTab.Opening?, with openWindow: OpenWindowAction) {
        let tab = BrowserTab(opening: opening)
        if let host = frontBrowserWindow {
            hosts[tab.id] = Weak(window: host)
            // Nothing came for it: never joined to a window opened later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { hosts.removeValue(forKey: tab.id) }
        }
        openWindow(id: windowID, value: tab)
    }

    /// A new tab of the window in front, showing what it shows: the same
    /// folder, or another shell on the same machine.
    static func duplicate(_ browser: BrowserModel?, with openWindow: OpenWindowAction) {
        if let terminal = browser?.shownTerminal {
            open(.terminal(TerminalRequest(machineID: terminal.request.machineID)), with: openWindow)
        } else if let location = browser?.location {
            open(.location(location), with: openWindow)
        } else {
            open(nil, with: openWindow)
        }
    }

    /// Called once a browser window has its `NSWindow`. A tab joins the
    /// window it was opened from.
    static func arrived(_ window: NSWindow, as tab: BrowserTab?) {
        if window.tabbingIdentifier != tabbingIdentifier { window.tabbingIdentifier = tabbingIdentifier }
        guard let tab, let host = hosts.removeValue(forKey: tab.id)?.window, host !== window,
              host.isVisible, host.tabbedWindows?.contains(window) != true else { return }
        host.addTabbedWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
    }

    /// The browser window nearest the front, if one is showing.
    static var frontBrowserWindow: NSWindow? {
        let browsers = Set(AppModel.shared.browsers.allObjects.compactMap { $0.window.map(ObjectIdentifier.init) })
        return NSApp.orderedWindows.first { browsers.contains(ObjectIdentifier($0)) && $0.isVisible && !$0.isMiniaturized }
    }
}
