import SwiftUI

/// Settings → About → Guides → How Unibrow Works → Architecture: how the code is organized, in brief.
/// Keep it in step with `docs/ARCHITECTURE.md`.
struct ArchitectureView: View {
    var body: some View {
        List {
            Section {
                DocRow(
                    title: "A SwiftUI App",
                    detail: "Screens are SwiftUI, with UIKit only where SwiftUI falls short: the terminal, the keyboard area under it, zooming photos, the swipe down that closes photos and videos, VLC and Quick Look. There's no server of its own; the app talks straight to your machines.",
                    systemImage: "swift"
                )
                DocRow(
                    title: "Shared Stores",
                    detail: "Seven objects made at launch are shared with every screen: the machines, the snippets, the favorites, the folders from the Files app, the folder open in Files, the SSH connections, and which services are online.",
                    systemImage: "shippingbox"
                )
                DocRow(
                    title: "A Mac App Alongside",
                    detail: "Unibrow for the Mac is a file browser and terminal for the same machines. The two apps share the code for machines, connections and files, kept in a folder called Core, and each has screens of its own.",
                    systemImage: "macbook.and.iphone"
                )
            }

            Section("Folders Shared With the Mac App") {
                DocRow(
                    title: "Machines",
                    detail: "What a machine is, saving them, their passwords, and the online checks. Favorites and Files app folders are here too.",
                    systemImage: "externaldrive"
                )
                DocRow(
                    title: "RemoteFiles",
                    detail: "One way to list folders, read files and change them, with SMB, SFTP and on-device versions, plus the bridge that feeds files to Apple's video player.",
                    systemImage: "folder.badge.gearshape"
                )
                DocRow(
                    title: "Transfers",
                    detail: "Copying files and folders between any two places, a queue for the copies, and deleting. The Mac app's uploads and downloads run on it.",
                    systemImage: "arrow.up.arrow.down"
                )
                DocRow(
                    title: "SSH",
                    detail: "The shared connections, terminal sessions and their settings, SFTP, snippets, quick actions, Get Info, Test Connection and known hosts.",
                    systemImage: "apple.terminal"
                )
                DocRow(
                    title: "Security",
                    detail: "The Keychain and the encrypted thumbnail cache.",
                    systemImage: "lock.shield"
                )
                DocRow(
                    title: "Backup and Shared",
                    detail: "The backup file, and the pieces both apps show: machine icons, tags, the server-key alert and the themes.",
                    systemImage: "square.on.square"
                )
            }

            Section("Folders for This App") {
                DocRow(
                    title: "App",
                    detail: "Launch, the shared stores, and the tabs.",
                    systemImage: "app"
                )
                DocRow(
                    title: "Features",
                    detail: "One folder per part of the app: Files (with Quick Look and Copy To), Gallery, Video, Terminal (with snippets), the Machines page and machine form, and Settings.",
                    systemImage: "square.grid.2x2"
                )
                DocRow(
                    title: "SMB",
                    detail: "The store behind Files (whichever protocol a folder uses) and the thumbnail pipeline.",
                    systemImage: "photo.on.rectangle"
                )
                DocRow(
                    title: "Shortcuts",
                    detail: "Run Quick Action, for the Shortcuts app and Siri.",
                    systemImage: "square.2.layers.3d"
                )
                DocRow(
                    title: "Shared",
                    detail: "Pieces used across screens: machine rows and tiles, the themes' colors, and the settings a backup keeps.",
                    systemImage: "rectangle.on.rectangle"
                )
            }

            Section("How It Fits Together") {
                DocRow(
                    title: "One Machine, Many Uses",
                    detail: "A machine can have file sharing (SMB), SSH, or both. Files and Terminal list the same machines, each showing the ones it can use.",
                    systemImage: "rectangle.3.group"
                )
                DocRow(
                    title: "Whichever Address Answers",
                    detail: "A machine can have several addresses, like a home one and a Tailscale one. Every connection tries them all at once and uses the first in the list that answers, remembered until the iPhone's network changes. A paused address stays in the list but isn't tried.",
                    systemImage: "arrow.triangle.branch"
                )
                DocRow(
                    title: "One Way to Read Files",
                    detail: "Everything in Files comes down to listing folders, reading parts of files and making new folders. SMB, SFTP and folders from the Files app all do that, so browsing, thumbnails, the photo viewer, both video players, Quick Look and Copy To work the same for each. The Mac app's uploads, downloads and deletes are built on the same thing.",
                    systemImage: "doc.on.doc"
                )
                DocRow(
                    title: "One SSH Connection per Machine",
                    detail: "The terminal, SFTP, Copy To, quick actions and Get Info each open their own channel on one shared connection, so a machine is signed in to once. Test Connection, Shortcuts and Siri use a connection of their own.",
                    systemImage: "point.3.connected.trianglepath.dotted"
                )
                DocRow(
                    title: "A Quick Action Is a Terminal",
                    detail: "A quick action runs in a real shell, and its sheet shows only what the command printed. Open in Terminal takes over that same shell, so you carry on where it left off.",
                    systemImage: "bolt"
                )
                DocRow(
                    title: "Where Things Are Saved",
                    detail: "Machines, snippets, favorites, Files app folders, settings and trusted keys in the app's settings storage; passwords in the Keychain; thumbnails in an encrypted cache. A file open in Quick Look is kept only until you close it.",
                    systemImage: "internaldrive"
                )
            }

            Section("Built On") {
                DocRow(
                    title: "Open Source Packages",
                    detail: "AMSMB2 for file sharing, Citadel and SwiftNIO SSH for SSH and SFTP, SwiftTerm for the terminal, and VLCKit for videos Apple's player can't play. Settings → Open Source Packages has versions and licenses.",
                    systemImage: "shippingbox.and.arrow.backward"
                )
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Architecture")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        ArchitectureView()
    }
}
