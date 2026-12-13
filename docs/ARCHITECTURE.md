# Architecture

How the Unibrow codebase is organized, and the few ideas that hold it together.

The app has a short version of this page at Settings → About → Docs → Architecture (`unibrow/Features/Settings/ArchitectureView.swift`). Keep the two in step.

---

## The basics

- **SwiftUI app** for iOS 26.5, in the Swift 5 language mode with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`: types are main-actor unless marked `nonisolated`. Background work (decoding, network reads) is explicit, e.g. `Task.detached` in `ThumbnailRenderer`.
- **UIKit** only where SwiftUI falls short: the terminal (`SSHTerminalSurface` wraps SwiftTerm's `TerminalView`), the keyboard area under it (`TerminalKeyboardController`, `TerminalKeyBar`), and the VLC player.
- **No backend.** The app talks only to the machines you add.
- **File-system-synchronized groups:** new files under `unibrow/` are picked up by the project automatically.

## Startup and shared state

`App/unibrowApp.swift` makes five stores and hands them to every screen as environment objects:

| Store | What it holds |
|---|---|
| `MachinesStore` | Saved machines (UserDefaults) and their passwords (Keychain) |
| `SSHSnippetsStore` | Snippets and snippet folders (UserDefaults) |
| `SMBStore` | The place open in Files, over SMB or SFTP, and its thumbnails |
| `SSHConnectionPool` | One shared SSH connection per machine |
| `MachineStatusStore` | Which services answer, for the status dots |

The theme (`AppTheme`) and light/dark mode come from `@AppStorage` and go down the environment too. `ContentView` has three tabs: Files, Terminal and Settings.

## Folders

```
unibrow/
├── App/            Launch, shared stores, tabs
├── Features/       One folder per part of the app
│   ├── Files/        Machines → places → folders; Copy To in SendTo/
│   ├── Gallery/      Full-screen photo viewer
│   ├── Video/        Apple's player, VLC, and the stream VLC reads
│   ├── Terminal/     Terminal tab, session screen, key bar, snippets panel, quick actions
│   ├── Machines/     The Machines page and machine form
│   └── Settings/     Every Settings page, including these docs
├── Machines/       Machine model, MachinesStore, passwords, status checks, migration
├── RemoteFiles/    RemoteFileSystem protocol, SMB, SFTP and Files app versions, AVFoundation loader
├── SMB/            SMBStore (Files' store, whatever the protocol) and Thumbnails/
├── SSH/            Connection pool, terminal sessions, SFTP, quick actions, snippets, known hosts
├── Security/       Keychain access and encrypted file storage
├── Shared/         Reusable views (machine rows/tiles, tags, doc rows), themes, backups
└── Resources/      Assets, app icons and their picker previews
```

Some names are older than what they hold: `SMBStore` and `SMBItem` serve SFTP places too, and `SMB/Thumbnails` makes thumbnails for both.

## Core ideas

### One machine, many uses

`Machine` (`Machines/Machine.swift`) is one computer with an optional `smb` service (with its shares) and an optional `ssh` service. Files shows machines with places (`machine.places`: each share, plus SFTP), and Terminal shows machines with SSH. Settings → Machines lists them all. The design is in `docs/plans/machines.md`. `MachineMigration` turned the old separate Files and Terminal connections into machines.

### One way to read files

`RemoteFileSystem` (`RemoteFiles/RemoteFileSystem.swift`) is what Files needs from a server: list a folder, read a byte range, and a few file operations. `SMBFileSystem` (AMSMB2) and `SFTPFileSystem` (Citadel) implement it, and so does `LocalFileSystem` for folders picked from the Files app (`FilesAppFoldersStore` keeps a bookmark to each; Files lists them under "Files App"). Everything built on it works for all three:

- browsing (`SMBDirectoryView`)
- thumbnails (`ThumbnailLoader`)
- the photo viewer (`ImageGalleryView`)
- Apple's player (`RemoteAssetResourceLoader`)
- VLC (`RemoteFileInputStream`)
- Copy To (`FileTransfer`)

### One SSH connection per machine

`SSHConnectionPool` hands out `SSHLease`s on one connection per machine. Each user opens its own channel on it:

- terminal shells (`SSHSession`)
- SFTP (`SFTPSession`)
- Copy To
- quick actions (`QuickActionRun`)

The connection closes 20 seconds after the last lease is released. A dead connection is retried once. Host keys are checked against `SSHKnownHostsStore` on every connect, and every connect path uses the same trust prompt (`hostKeyTrustAlert`).

### Streaming, not downloading

Videos and thumbnails read only the byte ranges they need, through the `RemoteFileSystem`. Nothing but thumbnails is written to disk. See `docs/PERFORMANCE.md`.

## Where things are saved

| What | Where |
|---|---|
| Machines, snippets, settings | UserDefaults (`@AppStorage` for settings) |
| Trusted host keys | UserDefaults (`ssh_known_hosts`) |
| Passwords | Keychain, `machine|<id>|smb` and `machine|<id>|ssh` |
| Thumbnails | Encrypted files in Caches (`ProtectedFileStorage`) |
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
| `docs/plans/` | Designs for bigger changes |

Security, Performance and Architecture each have a plain-language page in Settings → About → Docs; the plans feed the Roadmap page.
