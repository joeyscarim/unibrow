import SwiftUI

/// Settings → About → Security: how the app handles connections, passwords
/// and files, in plain terms. Keep it in step with `docs/SECURITY.md`.
struct SecurityView: View {
    var body: some View {
        List {
            Section {
                SecurityRow(
                    title: "Straight to Your Machines",
                    detail: "Files and terminals go directly between this iPhone and the machines you add. There are no Unibrow servers, accounts, analytics or tracking.",
                    systemImage: "lock.shield"
                )
            }

            Section("Connections") {
                SecurityRow(
                    title: "SSH and SFTP",
                    detail: "Always encrypted. The first time you connect to a machine, you're shown its key to trust; if that key ever changes, you're warned before anything is sent. Settings → Terminal → Known Hosts lists the keys you've trusted.",
                    systemImage: "apple.terminal"
                )
                SecurityRow(
                    title: "File Sharing (SMB)",
                    detail: "Encrypted when Use SMB3 Encryption is on for the machine. If the machine can't do it, the connection fails rather than quietly going unencrypted. With it off, someone on the same network could see what's sent.",
                    systemImage: "externaldrive.connected.to.line.below"
                )
                SecurityRow(
                    title: "Status Checks",
                    detail: "The Machines tab shows what's online by briefly opening a connection to each service's port. It doesn't sign in.",
                    systemImage: "dot.radiowaves.left.and.right"
                )
            }

            Section("Passwords") {
                SecurityRow(
                    title: "Kept in the Keychain",
                    detail: "Each machine's passwords are stored in the iOS Keychain, readable only while this iPhone is unlocked. Deleting a machine, or turning off one of its services, deletes them.",
                    systemImage: "key"
                )
                SecurityRow(
                    title: "Never in Backups",
                    detail: "Backups hold your machines and snippets, but no passwords. After restoring, you enter them again.",
                    systemImage: "externaldrive.badge.timemachine"
                )
            }

            Section("On This iPhone") {
                SecurityRow(
                    title: "Videos and Photos",
                    detail: "Read straight from the machine into memory as you watch or look. Nothing is saved to storage, and nothing is left once you close them.",
                    systemImage: "play.rectangle"
                )
                SecurityRow(
                    title: "Thumbnails",
                    detail: "Small previews are kept to save downloading them again. They're encrypted with a key that never leaves this iPhone, and can't be read while it's locked. Clearing the cache deletes the key too.",
                    systemImage: "photo.on.rectangle"
                )
                SecurityRow(
                    title: "Copying Through the Phone",
                    detail: "When Copy To goes through this iPhone, the file passes through in pieces in memory and isn't saved here.",
                    systemImage: "iphone"
                )
            }

            Section {
                SecurityRow(
                    title: "The File Doesn't Touch the Phone",
                    detail: "When the machine a file is on has SSH, it sends the file to the other machine itself. This iPhone only starts the copy and checks on it.",
                    systemImage: "arrow.left.arrow.right"
                )
                SecurityRow(
                    title: "Only If You Set It Up",
                    detail: "If one machine can't sign in to the other yet, Unibrow asks first. Set Up makes a key on the sending machine (~/.ssh/unibrow_transfers_ed25519) and adds it to ~/.ssh/authorized_keys on the other, labeled “unibrow transfers from …”. Delete that line to undo it.",
                    systemImage: "key.horizontal"
                )
                SecurityRow(
                    title: "It's a Full Login",
                    detail: "That key can do anything your user can on the other machine, not just copy files. Only set it up between machines you trust equally.",
                    systemImage: "exclamationmark.shield"
                )
            } header: {
                Text("Copying Directly Between Machines")
            }

            Section {
                SecurityRow(
                    title: "An Unlocked iPhone",
                    detail: "Unibrow has no passcode of its own. Anyone using your unlocked iPhone can open it and your machines.",
                    systemImage: "lock.open"
                )
                SecurityRow(
                    title: "The Machines Themselves",
                    detail: "Anyone who can sign in to one of your machines can see the same files you can.",
                    systemImage: "externaldrive"
                )
                SecurityRow(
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

private struct SecurityRow: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: systemImage)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        SecurityView()
    }
}
