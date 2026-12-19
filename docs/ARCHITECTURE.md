# Architecture

How the Unibrow codebase is organized, and the few ideas that hold it together.

The app has a short version of this page at Settings → About → Guides → How Unibrow Works → Architecture (`unibrow/Features/Settings/ArchitectureView.swift`). Keep the two in step.

---

## The basics

- **SwiftUI app** for iOS 26.5, in the Swift 5 language mode with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`: types are main-actor unless marked `nonisolated`. Background work (decoding, network reads) is explicit, e.g. `Task.detached` in `ThumbnailRenderer`.
- **UIKit** only where SwiftUI falls short: the terminal (`SSHTerminalSurface` wraps SwiftTerm's `TerminalView`), the keyboard area under it (`TerminalKeyboardController`, `TerminalKeyBar`), zooming photos, the VLC player, Quick Look (`QuickLookPreviewView`), the emoji field for snippet folders (`EditSnippetFolderView`), and the swipe down that closes photos and videos (`PullDownGesture`).
- **No backend.** The app talks only to the machines you add.
- **File-system-synchronized groups:** new files under `unibrow/` are picked up by the project automatically.

## Startup and shared state

`App/unibrowApp.swift` makes seven stores and hands them to every screen as environment objects:

| Store | What it holds |
|---|---|
| `MachinesStore` | Saved machines (UserDefaults) and their passwords (Keychain) |
| `SSHSnippetsStore` | Snippets and snippet folders (UserDefaults) |
| `FavoriteFoldersStore` | Favorite folders (UserDefaults) |
| `FilesAppFoldersStore` | Folders picked from the Files app, as bookmarks (UserDefaults) |
| `SMBStore` | The place open in Files (SMB, SFTP or a Files app folder) and its thumbnails |
| `SSHConnectionPool` | One shared SSH connection per machine |
| `MachineStatusStore` | Which services answer, for the status dots |

The theme (`AppTheme`) and light/dark mode come from `@AppStorage` and go down the environment too. `ContentView` has three tabs: Files, Terminal and Settings.

## Folders

```
unibrow/
├── App/            Launch, shared stores, tabs
├── Features/       One folder per part of the app
│   ├── Files/        Machines → places → folders, favorites, Quick Look; Copy To in SendTo/
│   ├── Gallery/      Full-screen photo viewer
│   ├── Video/        Apple's player, VLC, and the stream VLC reads
│   ├── Terminal/     Terminal tab, session screen, key bar, snippets panel, quick actions
│   ├── Machines/     The Machines page, machine form and Get Info
│   └── Settings/     The other Settings pages, including these docs
├── Machines/       Machine model, MachinesStore, passwords, status checks, migration, favorites, Files app folders
├── RemoteFiles/    RemoteFileSystem protocol, SMB, SFTP and Files app versions, AVFoundation loader
├── SMB/            SMBStore (Files' store, whatever the protocol), Models/ (SMBItem, sort order) and Thumbnails/
├── SSH/            Connection pool, terminal sessions, SFTP, quick actions, Get Info, Test Connection, snippets, known hosts
├── Shortcuts/      Run Quick Action for Shortcuts and Siri
├── Security/       Keychain access and encrypted file storage
├── Shared/         Reusable views and gestures (machine rows/tiles, tags, doc rows), themes, backups
└── Resources/      Assets, app icons and their picker previews
```

Some names are older than what they hold: `SMBStore` and `SMBItem` serve SFTP places and Files app folders too, and `SMB/Thumbnails` makes thumbnails for all of them.

## Core ideas

### One machine, many uses

`Machine` (`Machines/Machine.swift`) is one computer with an optional `smb` service (with its shares) and an optional `ssh` service. Files shows machines with places (`machine.places`: each share, plus SFTP), and Terminal shows machines with SSH. Settings → Machines lists them all. `MachineMigration` turned the old separate Files and Terminal connections into machines.

### Whichever address answers

A machine has a list of `addresses`, in the order to try: a home address, then a Tailscale one, say. `machine.host` is the first. `SavedSSHConnection` and `SavedConnection` carry the whole list (`candidateHosts`), and every connect path asks `ReachableAddress` (`Machines/ReachableAddress.swift`) which to use:

- It opens a TCP connection to every address at once (`PortProbe`) and picks the first in the list that answers, waiting on an earlier address until it answers or gives up.
- The answer is remembered per address list and port until `NWPathMonitor` reports a network change. `MachineStatusStore` checks through it too, so the status dots usually leave the answer ready and connecting doesn't wait.
- A failed connect forgets the answer, so the next try checks again.
- A machine with one address skips all of it.

The SSH pool, SMB (`SMBStore.connect(using:)`), Shortcuts (through its own pool) and the machine form's Test Connection (which tries every address and reports each) all go through it. Direct transfers can't, since the source machine may see the network differently: its check script tries each address in order and reports the one that signed in (`host=`).

Host keys stay per address, but `TOFUHostKeyValidator` takes the machine's other addresses: a first connection to a new address that shows a key already trusted at another of them is trusted without asking.

### One way to read files

`RemoteFileSystem` (`RemoteFiles/RemoteFileSystem.swift`) is what Files needs from a server: list a folder, read a byte range, and a few file operations. `SMBFileSystem` (AMSMB2) and `SFTPFileSystem` (Citadel) implement it, and so does `LocalFileSystem` for folders picked from the Files app (`FilesAppFoldersStore` keeps a bookmark to each; Files lists them under "Files App"). Everything built on it works for all three:

- browsing (`SMBDirectoryView`)
- thumbnails (`ThumbnailLoader`)
- the photo viewer (`ImageGalleryView`)
- Apple's player (`RemoteAssetResourceLoader`)
- VLC (`RemoteFileInputStream`)
- Quick Look (`FilePreviewDownload`)
- Copy To (`FileTransfer`)

### One SSH connection per machine

`SSHConnectionPool` hands out `SSHLease`s on one connection per machine, at whichever of its addresses answers. Each user opens its own channel on it:

- terminal shells (`SSHSession`)
- SFTP (`SFTPSession`)
- Copy To
- quick actions (`QuickActionRun`)
- Get Info (`MachineInfoLoader`)

The connection closes 20 seconds after the last lease is released. A dead connection is retried once. Host keys are checked against `SSHKnownHostsStore` on every connect, and every connect path uses the same trust prompt (`hostKeyTrustAlert`).

Two things skip the pool. Test Connection in the machine form (`SSHConnectionTester`) connects, signs in and disconnects. Shortcuts and Siri (`RunQuickActionIntent`) open their own connection and close it when the command finishes; with no screen to ask on, they refuse a key that isn't already trusted.

### A quick action is a terminal

`QuickActionRun` opens a shell in a terminal sized to its sheet (`ShellChannel`), waits for the prompt, and types one line. `QuickActionScript` builds that line and sorts what comes back: the line prints a marker, runs the command, prints another marker with the exit code, and then replaces the shell with a fresh login shell. The sheet shows only what's between the markers.

The fresh shell is what Open in Terminal carries on in. `QuickActionRun.handOff()` passes the open shell, its connection lease and the screen so far to `SSHSession.adopt(_:)`. If that machine already has a terminal open, the terminal is shown as it was and the quick action's shell is closed.

From Shortcuts, the same command runs without a terminal and returns plain text.

### Streaming, not downloading

Videos and thumbnails read only the byte ranges they need, through the `RemoteFileSystem`, and full-screen photos are held in memory. Two things are written to disk: encrypted thumbnails, and the file open in Quick Look, which needs a real file and is deleted when it closes. See `docs/PERFORMANCE.md`.

## Where things are saved

| What | Where |
|---|---|
| Machines, snippets, favorites, settings | UserDefaults (`@AppStorage` for most settings) |
| Files app folders | UserDefaults, as bookmarks that only work on this iPhone |
| Trusted host keys | UserDefaults (`ssh_known_hosts`) |
| Passwords | Keychain, `machine|<id>|smb` and `machine|<id>|ssh` |
| Thumbnails | Encrypted files in Caches (`ProtectedFileStorage`) |
| File open in Quick Look | `tmp/Previews/`, deleted when it closes |
| Backups | A JSON file you export (`AppBackup`); no passwords |

Details are in `docs/SECURITY.md`.

## Packages

All of these come in through Swift Package Manager:

- **AMSMB2:** SMB.
- **Citadel:** SSH and SFTP. It uses a fork of SwiftNIO SSH (`Wellz26/swift-nio-ssh`) and SwiftNIO.
- **SwiftTerm:** the terminal emulator.
- **VLCKit:** videos Apple's player can't play.

Versions and licenses are in `OpenSourcePackagesView`.

## Building

- `make debug` / `make release` build, install and launch on a connected iPhone (`scripts/install-device.sh`).
- `scripts/testflight.sh` archives and uploads to TestFlight.
- Signing lives in `Config/Signing.local.xcconfig`, which is git-ignored; `Config/Signing.example.xcconfig` shows the format.
- There's no test target yet. `PasswordStore` has an in-memory version (`InMemoryPasswordStore`) ready for one.

## Docs

| File | What it covers |
|---|---|
| `docs/SECURITY.md` | Threat model and data handling |
| `docs/PERFORMANCE.md` | How it stays fast |
| `docs/ARCHITECTURE.md` | This page |

Security, Performance and Architecture each have a plain-language page in Settings → About → Guides, under How Unibrow Works. The roadmap is there too (`RoadmapView`).
