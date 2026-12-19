import SwiftUI

/// Settings → About → Guides → How Unibrow Works → Security: how the app handles connections, passwords
/// and files, in plain terms. Keep it in step with `docs/SECURITY.md`.
struct SecurityView: View {
    var body: some View {
        List {
            Section {
                DocRow(
                    title: "Straight to Your Machines",
                    detail: "Files and terminals go directly between this iPhone and the machines you add. There are no Unibrow servers, accounts, analytics or tracking. AirPlay is an exception, and it's off unless you turn it on: videos can then play on a TV you pick.",
                    systemImage: "lock.shield"
                )
            }

            Section("Connections") {
                DocRow(
                    title: "SSH and SFTP",
                    detail: "Always encrypted. The first time you connect to a machine, you're shown its key to trust; if that key ever changes, you're warned before anything is sent. A machine with several addresses shows the same key at each, so you're only asked once. Settings → Terminal → Known Hosts lists the keys you've trusted.",
                    systemImage: "apple.terminal"
                )
                DocRow(
                    title: "File Sharing (SMB)",
                    detail: "Encrypted when SMB3 Encryption is on for the machine. If the machine can't do it, the connection fails rather than quietly going unencrypted. With it off, someone on the same network could see what's sent.",
                    systemImage: "externaldrive.connected.to.line.below"
                )
                DocRow(
                    title: "Status Checks",
                    detail: "The green and red dots next to each machine come from briefly opening a connection to each service's port, at each of its addresses. It doesn't sign in.",
                    systemImage: "dot.radiowaves.left.and.right"
                )
                DocRow(
                    title: "Get Info",
                    detail: "On a machine with SSH, Get Info runs a short script to read its system details, like memory and disk space. It changes nothing on the machine.",
                    systemImage: "info.circle"
                )
            }

            Section("Terminal and Quick Actions") {
                DocRow(
                    title: "Runs as You",
                    detail: "A quick action runs its saved command as your user, in the shell a terminal would open. That shell stays open until you close the sheet, so Open in Terminal can carry on in it.",
                    systemImage: "bolt.horizontal"
                )
                DocRow(
                    title: "Kept Out of Shell History",
                    detail: "The line Unibrow types to run a quick action is kept out of the machine's shell history. A shell set to save every line right away may still record it.",
                    systemImage: "clock.arrow.circlepath"
                )
                DocRow(
                    title: "No Reach Into the Phone",
                    detail: "Programs on your machines can't read or change this iPhone's clipboard, and links in their output don't open.",
                    systemImage: "hand.raised"
                )
                DocRow(
                    title: "Snippets Aren't Secret",
                    detail: "Snippets are saved as plain text, in the app and in backups. Don't put passwords or tokens in them.",
                    systemImage: "curlybraces"
                )
            }

            Section("Passwords") {
                DocRow(
                    title: "Kept in the Keychain",
                    detail: "Each machine's passwords are stored in the iOS Keychain, readable only while this iPhone is unlocked. Deleting a machine, or turning off one of its services, deletes them. They can move to a new iPhone in an encrypted device backup.",
                    systemImage: "key"
                )
                DocRow(
                    title: "Not in Unibrow Backups",
                    detail: "Backups hold your machines, snippets, favorites and settings, but no passwords or trusted server keys. After restoring, you enter passwords again.",
                    systemImage: "externaldrive.badge.timemachine"
                )
            }

            Section("On This iPhone") {
                DocRow(
                    title: "Files App Folders",
                    detail: "Unibrow can only open the folders you pick, such as ones in iCloud Drive. If a file isn't on this iPhone yet, iOS or the app it belongs to downloads it.",
                    systemImage: "folder"
                )
                DocRow(
                    title: "Videos and Photos",
                    detail: "Videos, and JPEG, PNG, GIF and WebP photos, are read straight from the machine into memory as you watch or look. Nothing is saved to storage. Other photo formats, like HEIC, open in Quick Look (below).",
                    systemImage: "play.rectangle"
                )
                DocRow(
                    title: "Other Files",
                    detail: "Documents, text, audio and photo formats like HEIC open in Quick Look, which needs a copy on the phone. It's kept in a protected temporary folder that can't be read while the phone is locked, and deleted as soon as you close it. There's no share button, web pages and SVGs are shown as text, and nothing in them runs.",
                    systemImage: "doc.text.magnifyingglass"
                )
                DocRow(
                    title: "Thumbnails",
                    detail: "Small previews are kept to save downloading them again. They're encrypted with a key that never leaves this iPhone, their file names don't say which file they're for, and they can't be read while it's locked. Clearing the cache deletes the key too.",
                    systemImage: "photo.on.rectangle"
                )
                DocRow(
                    title: "Copying Through the Phone",
                    detail: "When Copy To goes through this iPhone, the file passes through in pieces in memory and isn't saved here.",
                    systemImage: "iphone"
                )
            }

            Section {
                DocRow(
                    title: "The File Doesn't Touch the Phone",
                    detail: "When the machine a file is on has SSH, it sends the file to the other machine itself. This iPhone only starts the copy and checks on it.",
                    systemImage: "arrow.left.arrow.right"
                )
                DocRow(
                    title: "Only If You Set It Up",
                    detail: "If one machine can't sign in to the other yet, Unibrow asks first. Set Up makes a key on the sending machine (~/.ssh/unibrow_transfers_ed25519) and adds it to ~/.ssh/authorized_keys on the other, labeled “unibrow transfers from …”. Delete that line to undo it.",
                    systemImage: "key.horizontal"
                )
                DocRow(
                    title: "It's a Full Login",
                    detail: "That key can do anything your user can on the other machine, not just copy files. Only set it up between machines you trust equally.",
                    systemImage: "exclamationmark.shield"
                )
            } header: {
                Text("Copying Directly Between Machines")
            }

            Section {
                DocRow(
                    title: "Only Your Quick Actions",
                    detail: "Shortcuts and Siri can run snippets you've made quick actions, with the command you saved. They can't send a command of their own.",
                    systemImage: "bolt"
                )
                DocRow(
                    title: "Only When Unlocked",
                    detail: "Quick actions don't run from the Lock Screen. Siri asks you to unlock first.",
                    systemImage: "lock.iphone"
                )
                DocRow(
                    title: "Only Trusted Machines",
                    detail: "A shortcut never trusts a new or changed server key, because there's no one to check it. Connect once in Unibrow first.",
                    systemImage: "checkmark.shield"
                )
            } header: {
                Text("Shortcuts and Siri")
            }

            Section {
                DocRow(
                    title: "An Unlocked iPhone",
                    detail: "Unibrow has no passcode of its own. Anyone using your unlocked iPhone can open it and your machines.",
                    systemImage: "lock.open"
                )
                DocRow(
                    title: "The Machines Themselves",
                    detail: "Anyone who can sign in to one of your machines can see the same files you can.",
                    systemImage: "externaldrive"
                )
                DocRow(
                    title: "Jailbroken Devices",
                    detail: "The protections above rely on iOS keeping each app's data private.",
                    systemImage: "iphone.slash"
                )
            } header: {
                Text("What It Can't Protect Against")
            } footer: {
                Text("Found a security problem? Please report it privately to the developer rather than publicly.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Security")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        SecurityView()
    }
}
