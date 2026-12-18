import AppIntents
import Citadel
import Foundation
import NIOCore

// Quick actions in Siri and the Shortcuts app.
//
// Kept safe on purpose:
// - Only snippets marked as quick actions (and set to run, not just type) can
//   be run, and only their saved command: a shortcut can't send its own.
// - The phone has to be unlocked: from the Lock Screen, Siri asks to unlock.
// - Machines must already be trusted. A new or changed host key is refused
//   here, never accepted, because there's no one to show its fingerprint to.
// - A quick action in a folder for one machine only runs on that machine.

/// A quick action, as Shortcuts and Siri see it.
nonisolated struct QuickActionEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Quick Action")
    static let defaultQuery = QuickActionQuery()

    let id: UUID
    let name: String
    let folderName: String?

    var displayRepresentation: DisplayRepresentation {
        if let folderName {
            DisplayRepresentation(title: "\(name)", subtitle: "\(folderName)")
        } else {
            DisplayRepresentation(title: "\(name)")
        }
    }

    /// Quick actions Shortcuts may run: marked as quick actions, and set to
    /// run rather than type into a terminal.
    static func all() -> [QuickActionEntity] {
        let saved = SSHSnippetsStore.saved()
        return saved.snippets
            .filter { $0.isQuickAction && $0.runImmediately }
            .map { snippet in
                QuickActionEntity(
                    id: snippet.id,
                    name: snippet.displayName,
                    folderName: saved.folders.first { $0.id == snippet.folderID }?.displayName
                )
            }
    }
}

nonisolated struct QuickActionQuery: EntityStringQuery {
    func entities(for identifiers: [QuickActionEntity.ID]) async throws -> [QuickActionEntity] {
        QuickActionEntity.all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [QuickActionEntity] {
        QuickActionEntity.all().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [QuickActionEntity] {
        QuickActionEntity.all()
    }
}

/// A machine with SSH in Terminal, to run a quick action on.
nonisolated struct MachineEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Machine")
    static let defaultQuery = MachineQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    @MainActor
    static func all() -> [MachineEntity] {
        MachinesStore().machines
            .filter(\.appearsInTerminal)
            .map { MachineEntity(id: $0.id, name: $0.name) }
    }
}

nonisolated struct MachineQuery: EntityQuery {
    func entities(for identifiers: [MachineEntity.ID]) async throws -> [MachineEntity] {
        await MachineEntity.all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MachineEntity] {
        await MachineEntity.all()
    }
}

/// Runs a quick action over SSH and returns what it printed.
nonisolated struct RunQuickActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Quick Action"
    static let description = IntentDescription(
        "Runs one of your Unibrow quick actions on a machine over SSH and gives back what it printed.",
        categoryName: "Terminal"
    )
    /// Never from the Lock Screen without unlocking.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "Quick Action")
    var quickAction: QuickActionEntity

    @Parameter(
        title: "Machine",
        description: "Leave empty for quick actions in a folder for one machine, or when you only have one machine."
    )
    var machine: MachineEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$quickAction) on \(\.$machine)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let saved = SSHSnippetsStore.saved()
        // Checked again here: an ID from an old shortcut may no longer be a quick action.
        guard let snippet = saved.snippets.first(where: { $0.id == quickAction.id }) else {
            throw QuickActionIntentError("That quick action no longer exists.")
        }
        guard snippet.isQuickAction else {
            throw QuickActionIntentError("“\(snippet.displayName)” isn't a quick action any more.")
        }
        guard snippet.runImmediately else {
            throw QuickActionIntentError("“\(snippet.displayName)” only types into a terminal, so it can't run from Shortcuts.")
        }

        let machinesStore = MachinesStore()
        let target = try await resolveMachine(for: snippet, folders: saved.folders, store: machinesStore)
        guard let connection = target.sshConnection else {
            throw QuickActionIntentError("\(target.name) doesn't have SSH set up.")
        }
        let password = machinesStore.password(for: target, kind: .ssh)
        guard !password.isEmpty else {
            throw QuickActionIntentError("There's no SSH password saved for \(target.name).")
        }

        let result = try await QuickActionIntentRunner.run(snippet.command, on: connection, password: password)

        let summary: String
        if result.exitCode == 0 {
            summary = result.output.isEmpty ? "Done on \(target.name)." : Self.tail(of: result.output)
        } else {
            let prefix = "Finished with exit code \(result.exitCode) on \(target.name)."
            summary = result.output.isEmpty ? prefix : prefix + "\n\n" + Self.tail(of: result.output)
        }
        return .result(value: result.output, dialog: IntentDialog(stringLiteral: summary))
    }

    /// The machine to run on: the folder's own machine if it has one, the
    /// one picked, the only one there is, or else ask.
    @MainActor
    private func resolveMachine(for snippet: SSHSnippet, folders: [SnippetFolder], store: MachinesStore) async throws -> Machine {
        let terminalMachines = store.machines.filter(\.appearsInTerminal)

        if let folderMachineID = folders.first(where: { $0.id == snippet.folderID })?.machineID {
            guard let folderMachine = terminalMachines.first(where: { $0.id == folderMachineID }) else {
                throw QuickActionIntentError("The machine for “\(snippet.displayName)” isn't in Terminal any more.")
            }
            if let machine, machine.id != folderMachine.id {
                throw QuickActionIntentError("“\(snippet.displayName)” only runs on \(folderMachine.name).")
            }
            return folderMachine
        }

        if let machine {
            guard let picked = terminalMachines.first(where: { $0.id == machine.id }) else {
                throw QuickActionIntentError("\(machine.name) isn't in Terminal any more.")
            }
            return picked
        }

        switch terminalMachines.count {
        case 0:
            throw QuickActionIntentError("There are no machines with SSH in Terminal.")
        case 1:
            return terminalMachines[0]
        default:
            let choices = terminalMachines.map { MachineEntity(id: $0.id, name: $0.name) }
            let chosen = try await $machine.requestDisambiguation(
                among: choices,
                dialog: IntentDialog("Run “\(snippet.displayName)” on which machine?")
            )
            guard let picked = terminalMachines.first(where: { $0.id == chosen.id }) else {
                throw QuickActionIntentError("That machine isn't in Terminal any more.")
            }
            return picked
        }
    }

    /// The end of the output, short enough to read in a Siri or Shortcuts dialog.
    private static func tail(of output: String) -> String {
        let limit = 1_000
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? "…" + String(trimmed.suffix(limit)) : trimmed
    }
}

/// Runs one command for Shortcuts on its own short-lived connection.
@MainActor
enum QuickActionIntentRunner {
    struct Result {
        let output: String
        let exitCode: Int
    }

    static func run(_ command: String, on connection: SavedSSHConnection, password: String) async throws -> Result {
        // Its own pool, closed straight after: Shortcuts may run while the app isn't open.
        let pool = SSHConnectionPool(idleTimeout: .zero)
        let lease: SSHLease
        do {
            // No one can check a fingerprint from here: refuse new or changed keys.
            lease = try await pool.acquire(connection, password: password, purpose: .quickAction) { _ in false }
        } catch is SSHHostKeyRejectedError {
            let hosts = connection.candidateHosts
            let knownCount = hosts.filter { SSHKnownHostsStore.knownKey(host: $0, port: connection.port) != nil }.count
            let message = if knownCount == 0 {
                "Unibrow hasn't connected to \(connection.name) yet. Open it in Unibrow once to check and trust its host key."
            } else if knownCount < hosts.count {
                "\(connection.name)'s host key is new at the address it answered on, or has changed. Open it in Unibrow to check it."
            } else {
                "\(connection.name)'s host key has changed, which can mean someone is intercepting the connection. Open it in Unibrow to check it."
            }
            throw QuickActionIntentError(message)
        } catch {
            throw QuickActionIntentError(SSHSession.describe(error))
        }
        defer { lease.release() }

        var output = ""
        var exitCode: Int?
        do {
            try await lease.client.withExec(QuickActionRun.commandLine(for: command)) { inbound, _ in
                do {
                    for try await chunk in inbound {
                        switch chunk {
                        case .stdout(let buffer), .stderr(let buffer):
                            output += QuickActionRun.strippingEscapes(String(buffer: buffer))
                            if output.count > QuickActionRun.maxOutput {
                                output = String(output.suffix(QuickActionRun.maxOutput))
                            }
                        }
                    }
                    exitCode = 0
                } catch let failure as SSHClient.CommandFailed {
                    exitCode = failure.exitCode
                }
            }
        } catch {
            // Closing the channel can fail after the command already finished;
            // the server had closed it. Only a real failure is reported.
            guard exitCode != nil else {
                throw QuickActionIntentError(SSHSession.describe(error))
            }
        }
        return Result(output: output, exitCode: exitCode ?? 0)
    }
}

nonisolated struct QuickActionIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var localizedStringResource: LocalizedStringResource {
        "\(message)"
    }
}

/// Siri phrases, and the action listed under Unibrow in the Shortcuts app.
nonisolated struct UnibrowShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunQuickActionIntent(),
            phrases: [
                "Run \(\.$quickAction) in \(.applicationName)",
                "Run a quick action in \(.applicationName)",
            ],
            shortTitle: "Run Quick Action",
            systemImageName: "bolt"
        )
    }

    /// Lets Siri know the quick actions' current names, after they change.
    static func refreshQuickActionNames() {
        updateAppShortcutParameters()
    }
}
