import Foundation
import Testing

/// The saved snippets and their folders: what both apps keep, what a backup
/// brings over, and what older builds saved.
@MainActor
@Suite
struct SnippetsStoreTests {
    private let defaults = MemoryDefaults()

    /// A store over the same saved data, as the next launch would make.
    private func makeStore() -> SSHSnippetsStore {
        SSHSnippetsStore(defaults: defaults)
    }

    private final class Counter {
        var count = 0
    }

    private func names(_ snippets: [SSHSnippet]) -> [String] {
        snippets.map(\.name)
    }

    // MARK: Snippets

    @Test func snippetsAreKeptFromOneLaunchToTheNext() {
        let first = makeStore()
        #expect(first.snippets.isEmpty)
        #expect(first.folders.isEmpty)

        let folder = first.addFolder(named: "Docker", emoji: "🐳")
        first.add(SSHSnippet(name: "Disk", command: "df -h"))
        first.add(SSHSnippet(name: "Running", command: "docker ps", runImmediately: false, folderID: folder.id, isQuickAction: true))

        let second = makeStore()
        #expect(second.snippets == first.snippets)
        #expect(second.folders == first.folders)
        #expect(names(second.snippets(in: nil)) == ["Disk"])
        #expect(names(second.snippets(in: folder.id)) == ["Running"])
        #expect(second.snippets(in: folder.id).first?.runImmediately == false)
    }

    @Test func aSnippetCanBeChangedMovedAndDeleted() throws {
        let store = makeStore()
        let folder = store.addFolder(named: "Web")
        var snippet = SSHSnippet(name: "Deploy", command: "./deploy.sh")
        store.add(snippet)

        snippet.command = "./deploy.sh --now"
        store.update(snippet)
        #expect(store.snippets.first?.command == "./deploy.sh --now")

        store.move(snippet, to: folder.id)
        #expect(store.snippets(in: nil).isEmpty)
        #expect(names(store.snippets(in: folder.id)) == ["Deploy"])

        #expect(store.quickActions.isEmpty)
        store.setQuickAction(try #require(store.snippets.first), true)
        #expect(names(store.quickActions) == ["Deploy"])

        // Changing one that isn't there adds nothing.
        store.update(SSHSnippet(name: "Stranger", command: "true"))
        #expect(store.snippets.count == 1)

        store.delete(snippet)
        #expect(store.snippets.isEmpty)
        #expect(makeStore().snippets.isEmpty)
    }

    @Test func everySaveIsToldOf() {
        let saves = Counter()
        let store = SSHSnippetsStore(defaults: defaults) { saves.count += 1 }
        let atStart = saves.count
        store.add(SSHSnippet(name: "One", command: "true"))
        #expect(saves.count > atStart)
        let afterAdding = saves.count
        store.addFolder(named: "Folder")
        #expect(saves.count > afterAdding)
    }

    // MARK: Folders

    @Test func foldersAreKeptInNameOrderTheWayFinderSorts() {
        let store = makeStore()
        for name in ["Zed", "alpha", "Beta 10", "Beta 2"] {
            store.addFolder(named: name)
        }
        #expect(store.folders.map(\.name) == ["alpha", "Beta 2", "Beta 10", "Zed"])

        var renamed = store.folders[0]
        renamed.name = "Omega"
        store.updateFolder(renamed)
        #expect(store.folders.map(\.name) == ["Beta 2", "Beta 10", "Omega", "Zed"])
    }

    @Test func aFolderShowsOnItsOwnMachineOrOnAll() {
        let store = makeStore()
        let nas = UUID(), web = UUID()
        store.addFolder(named: "Everywhere")
        store.addFolder(named: "NAS only", emoji: "🐧", machineID: nas)
        store.addFolder(named: "Web only", machineID: web)

        #expect(store.folders(onMachine: nas).map(\.name) == ["Everywhere", "NAS only"])
        #expect(store.folders(onMachine: web).map(\.name) == ["Everywhere", "Web only"])
        #expect(store.folders(onMachine: UUID()).map(\.name) == ["Everywhere"])
        #expect(store.folders.first { $0.name == "NAS only" }?.displayName == "🐧 NAS only")
        #expect(store.folder(withID: nil) == nil)
    }

    @Test func deletingAFolderKeepsItsSnippets() {
        let store = makeStore()
        let folder = store.addFolder(named: "Going")
        let other = store.addFolder(named: "Staying")
        store.add(SSHSnippet(name: "Inside", command: "true", folderID: folder.id))
        store.add(SSHSnippet(name: "Elsewhere", command: "true", folderID: other.id))

        store.deleteFolder(folder)
        #expect(store.folders.map(\.name) == ["Staying"])
        #expect(names(store.snippets(in: nil)) == ["Inside"])
        #expect(names(store.snippets(in: other.id)) == ["Elsewhere"])
    }

    // MARK: Backups

    @Test func aBackupAddsWhatIsNewAndLeavesTheRestAlone() {
        let store = makeStore()
        let kept = store.addFolder(named: "Kept")
        let mine = SSHSnippet(name: "Mine", command: "echo mine", folderID: kept.id)
        store.add(mine)

        let brought = SnippetFolder(name: "Brought", machineID: UUID())
        var changedElsewhere = mine
        changedElsewhere.command = "echo theirs"
        let added = store.restore(
            snippets: [
                changedElsewhere,
                SSHSnippet(name: "In a folder", command: "a", folderID: brought.id),
                SSHSnippet(name: "Loose", command: "b"),
                // Its folder is neither here nor in the backup.
                SSHSnippet(name: "Orphan", command: "c", folderID: UUID()),
            ],
            folders: [kept, brought]
        )

        #expect(added == 3)
        #expect(store.folders.map(\.name) == ["Brought", "Kept"])
        // One that's already here stays as it is here.
        #expect(store.snippets.first { $0.id == mine.id }?.command == "echo mine")
        #expect(names(store.snippets(in: brought.id)) == ["In a folder"])
        #expect(names(store.snippets(in: nil)) == ["Loose", "Orphan"])

        // The same backup again adds nothing.
        #expect(store.restore(snippets: [changedElsewhere], folders: [kept, brought]) == 0)
        #expect(store.snippets.count == 4)
        #expect(store.folders.count == 2)
        #expect(makeStore().snippets.count == 4)
    }

    // MARK: What older builds saved

    @Test func aMachineOnEachSnippetMovesToTheFolder() throws {
        let nas = UUID(), web = UUID()
        let oneMachine = SnippetFolder(name: "One machine")
        let twoMachines = SnippetFolder(name: "Two machines")
        let already = SnippetFolder(name: "Already set", machineID: web)
        defaults.set(try JSONEncoder().encode([oneMachine, twoMachines, already]), forKey: "ssh_snippet_folders")

        func old(_ name: String, in folder: SnippetFolder?, machine: UUID?) -> [String: Any] {
            var snippet: [String: Any] = ["id": UUID().uuidString, "name": name, "command": "true", "runImmediately": true]
            snippet["folderID"] = folder?.id.uuidString
            snippet["machineID"] = machine?.uuidString
            return snippet
        }
        let saved = [
            old("a", in: oneMachine, machine: nas),
            old("b", in: oneMachine, machine: nas),
            old("c", in: twoMachines, machine: nas),
            old("d", in: twoMachines, machine: web),
            old("e", in: already, machine: nas),
            old("f", in: nil, machine: nas),
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: "ssh_snippets")
        #expect(defaults.text(forKey: "ssh_snippets").contains("machineID"))

        let store = makeStore()
        #expect(store.snippets.count == 6)
        // All of a folder's snippets were for the same machine: the folder is now.
        #expect(store.folder(withID: oneMachine.id)?.machineID == nas)
        // They disagreed: the folder shows everywhere again.
        #expect(store.folder(withID: twoMachines.id)?.machineID == nil)
        // A folder that has a machine keeps it.
        #expect(store.folder(withID: already.id)?.machineID == web)
        // Saved again without the old field, so this happens once.
        #expect(!defaults.text(forKey: "ssh_snippets").contains("machineID"))
        #expect(makeStore().folder(withID: oneMachine.id)?.machineID == nas)
    }

    @Test func snippetsFromBeforeQuickActionsStillRead() throws {
        let id = UUID()
        func decode(_ extra: String) throws -> SSHSnippet {
            let json = "{\"id\":\"\(id.uuidString)\",\"name\":\"Old\",\"command\":\"uptime\",\"runImmediately\":true\(extra)}"
            return try JSONDecoder().decode(SSHSnippet.self, from: Data(json.utf8))
        }
        #expect(try decode("").isQuickAction == false)
        #expect(try decode("").folderID == nil)
        // Quick actions were briefly called favorites.
        #expect(try decode(",\"isFavorite\":true").isQuickAction)
        #expect(try decode(",\"isFavorite\":true,\"isQuickAction\":false").isQuickAction == false)

        // And folders from before they had an emoji or a machine.
        let folder = try JSONDecoder().decode(
            SnippetFolder.self, from: Data("{\"id\":\"\(id.uuidString)\",\"name\":\"Old folder\"}".utf8)
        )
        #expect(folder.emoji == nil)
        #expect(folder.machineID == nil)
        #expect(folder.displayName == "Old folder")
        #expect(folder.shows(onMachine: UUID()))
    }

    // MARK: Typing a snippet

    @Test func aSnippetIsTypedTheWayTheKeyboardWould() {
        func typed(_ snippet: SSHSnippet) -> String {
            String(decoding: snippet.terminalBytes, as: UTF8.self)
        }
        #expect(typed(SSHSnippet(name: "", command: "ls -la")) == "ls -la\r")
        // Without Run Immediately it's left at the prompt.
        #expect(typed(SSHSnippet(name: "", command: "sudo nano ", runImmediately: false)) == "sudo nano ")
        // Several lines: each ends with Return, whichever line endings it was saved with.
        #expect(typed(SSHSnippet(name: "", command: "one\ntwo\r\nthree")) == "one\rtwo\rthree\r")
        // A snippet without a name goes by its command.
        #expect(SSHSnippet(name: "", command: "uptime").displayName == "uptime")
        #expect(SSHSnippet(name: "Up", command: "uptime").displayName == "Up")
    }
}
