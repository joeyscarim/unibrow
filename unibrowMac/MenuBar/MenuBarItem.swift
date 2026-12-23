import Combine
import SwiftUI
import Foundation

/// A command in Unibrow's menu in the menu bar: a script of yours run on this
/// Mac, a command run on one of the machines over SSH, or one of your quick
/// actions run on a machine chosen for it.
///
/// An action runs one thing. A switch has a way to turn something on and a
/// way to turn it off, and shows a checkmark while it's on.
struct MenuBarItem: Identifiable, Codable, Equatable, Hashable {
    enum Place: Codable, Equatable, Hashable {
        /// A script in the app's scripts folder (`MenuBarScripts`), by file name.
        case script(String)
        /// A machine, by its ID, which runs the command in its login shell.
        case machine(UUID)
    }

    enum Kind: String, Codable, CaseIterable {
        case action
        case toggle
    }

    let id: UUID
    var name: String
    var place: Place
    var kind: Kind
    /// For a script, the arguments it's given; for a machine, the command.
    /// A switch runs this to turn on.
    var run: String
    /// A switch runs this to turn off.
    var turnOff: String
    /// What says whether a switch is on: it's on when this succeeds (ends
    /// with exit code 0). Empty to go by what Unibrow last did instead.
    var check: String
    /// A quick action (an `SSHSnippet`) this item runs on the machine in
    /// `place`, instead of a command of its own. Its name and command are the
    /// snippet's as they are when it's shown or chosen, so changing the
    /// snippet changes the item.
    var quickActionID: UUID?

    init(
        id: UUID = UUID(),
        name: String,
        place: Place,
        kind: Kind = .action,
        run: String,
        turnOff: String = "",
        check: String = "",
        quickActionID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.place = place
        self.kind = kind
        self.run = run
        self.turnOff = turnOff
        self.check = check
        self.quickActionID = quickActionID
    }

    /// One of your quick actions, on a machine chosen for it.
    static func quickAction(_ snippet: SSHSnippet, on machineID: UUID, id: UUID = UUID()) -> MenuBarItem {
        MenuBarItem(id: id, name: "", place: .machine(machineID), run: "", quickActionID: snippet.id)
    }

    var isToggle: Bool { kind == .toggle }

    var isQuickAction: Bool { quickActionID != nil }

    /// The quick action it runs, as it is now. nil when it isn't one, or the
    /// snippet has been deleted or is no longer a quick action.
    @MainActor var quickAction: SSHSnippet? {
        guard let quickActionID else { return nil }
        return AppModel.shared.snippets.snippets.first { $0.id == quickActionID && $0.isQuickAction }
    }

    var hasCheck: Bool {
        isToggle && !check.trimmingCharacters(in: .whitespaces).isEmpty
    }

    @MainActor var title: String {
        if isQuickAction { return quickAction?.menuTitle ?? "Missing Quick Action" }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        switch place {
        case .script(let file): return run.isEmpty ? file : "\(file) \(run)"
        case .machine: return run
        }
    }
}

/// The menu bar's items, in the order they're shown, kept in UserDefaults.
/// They're the Mac's own: backups don't carry them, so nothing brought over
/// from elsewhere becomes something that runs on this Mac.
@MainActor
final class MenuBarItemsStore: ObservableObject {
    @Published private(set) var items: [MenuBarItem] = [] {
        didSet { save() }
    }

    private let defaults: UserDefaults
    static let storageKey = "menu_bar_items"

    /// - Parameter defaults: Where they're kept. The demo hands it a store of its own.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([MenuBarItem].self, from: data) {
            items = saved
        }
    }

    func item(withID id: UUID) -> MenuBarItem? {
        items.first { $0.id == id }
    }

    func add(_ item: MenuBarItem) {
        items.append(item)
    }

    func update(_ item: MenuBarItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
    }

    func delete(_ item: MenuBarItem) {
        items.removeAll { $0.id == item.id }
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
