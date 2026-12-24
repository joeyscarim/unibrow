# Architecture

How the Unibrow codebase is organized, and the few ideas that hold it together.

There are two apps in one project: Unibrow for the iPhone, and Unibrow for the Mac, a file browser and terminal for the same machines. What they have in common lives in `Core/`.

The iPhone app has a short version of this page at Settings → About → Guides → How Unibrow Works → Architecture (`unibrow/Features/Settings/ArchitectureView.swift`). Keep the two in step.

---

## The basics

- **Two SwiftUI apps**, for iOS 26.5 and macOS 26, in the Swift 5 language mode with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`: types are main-actor unless marked `nonisolated`. Background work (decoding, network reads, copying) is explicit, e.g. `Task.detached` in `ThumbnailRenderer` and `@concurrent` in `CopyEngine`.
- **UIKit** on the iPhone only where SwiftUI falls short: the terminal (`SSHTerminalSurface` wraps SwiftTerm's `TerminalView`), the keyboard area under it (`TerminalKeyboardController`, `TerminalKeyBar`), zooming photos, the VLC player, Quick Look (`QuickLookPreviewView`), the emoji field for snippet folders (`EditSnippetFolderView`), and the swipe down that closes photos and videos (`PullDownGesture`).
- **AppKit** on the Mac only where SwiftUI falls short: the files in a folder (`FileTable` wraps an `NSTableView` and `FileIconView` an `NSCollectionView`, for dragging to and from Finder, renaming in place and typing to select), the terminal (`TerminalSurface` wraps SwiftTerm's `TerminalView`), and the alerts and file panels a window shows (`NSAlert`, `NSOpenPanel`).
- **No backend.** The apps talk only to the machines you add.
- **File-system-synchronized groups:** new files under `Core/`, `unibrow/`, `unibrowMac/`, `unibrowMacIcons/`, `unibrowDockTile/` and `CoreTests/` are picked up by the project automatically.

## Targets and folders

| Target | What it is | Built from |
|---|---|---|
| `unibrow` | The iPhone app | `Core/` and `unibrow/` |
| `unibrowMac` | The Mac app, `Unibrow.app` | `Core/`, `unibrowMac/` and `unibrowMacIcons/` |
| `unibrowDockTile` | The Mac app's Dock tile plug-in, built into it at `Contents/PlugIns` | `unibrowMacIcons/` and `unibrowDockTile/` |
| `CoreTests` | Tests of the shared code, run on the Mac | `Core/` and `CoreTests/` |

Everything in `Core/` is compiled into both apps and the tests, so it can't use UIKit, AppKit, SwiftTerm or VLCKit. Something only one app needs goes in that app's folder.

```
Core/               Shared by both apps
├── Machines/         Machine model, MachinesStore, passwords, status checks, migration, favorites, Files app folders
├── RemoteFiles/      RemoteFileSystem protocol; SMB, SFTP and local-folder versions; AVFoundation loader; preview rules
├── Transfers/        Copy engine, transfer jobs and queue, deleting, how a place is connected to, copies a machine does itself
├── SSH/              Connection pool, terminal sessions and their settings, SFTP, snippets and their store, quick actions, controlling a Mac or Linux computer from the touchpad, Get Info, Test Connection, known hosts
├── SMB/              Saved share connections and Models/ (SMBItem, sort order)
├── Security/         Keychain access and encrypted file storage
├── Backup/           The backup file (AppBackup)
├── Shared/           Views both apps show: machine icons, tags, the server-key alert; the themes
└── Resources/        Logos both apps use

unibrow/            The iPhone app
├── App/              Launch, shared stores, tabs
├── Features/         One folder per part of the app
│   ├── Files/          Machines → places → folders, favorites, Quick Look; Copy To in SendTo/
│   ├── Gallery/        Full-screen photo viewer
│   ├── Video/          Apple's player, VLC, and the stream VLC reads
│   ├── Terminal/       Terminal tab, session screen, key bar, snippets, touchpad, quick actions
│   ├── Machines/       The Machines page, machine form and Get Info
│   └── Settings/       The other Settings pages, including these docs
├── SMB/              SMBStore (Files' store, whatever the protocol) and Thumbnails/
├── Shortcuts/        Run Quick Action for Shortcuts and Siri
├── Shared/           Reusable views and gestures (machine rows/tiles, doc rows), the themes' colors, backup settings
└── Resources/        Assets, app icons and their picker previews

unibrowMac/         The Mac app
├── App/              Launch, menus, what every window shares (AppModel)
├── Browser/          The browser window: sidebar, file list and icons, path bar, the Copy To sheet, and the model behind them
├── Transfers/        The Transfers window
├── Terminal/         The terminal pane, quick action windows, the Terminal menu, the snippet editors
├── Editing/          Files open in other apps, uploaded when saved
├── MenuBar/          The menu in the menu bar, what runs its items, and Dock or menu bar
├── Machines/         The machine form
├── Settings/         Settings: importing a backup, the terminal, snippets, the menu bar, the app icon, trusted servers
├── Support/          File kinds and icons, temporary files, demo machines and the window check
└── Resources/        The Mac app icon

unibrowMacIcons/    The icons to choose from on the Mac, built into the app and the plug-in
unibrowDockTile/    The Dock tile plug-in, which keeps the chosen icon in the Dock

CoreTests/          Tests of Core, in folders named like Core's
├── RemoteFiles/      Paths, previews, the Files app, SMB's rules, SFTP against a real server
├── SSH/              Machine info, quick actions, snippets, the touchpad's remote control, the terminal against a real server
├── Shared/           Shell words
├── Transfers/        Copies, deletes, the queue, direct copies between machines
└── Support/          Test folders, a file system that fails on cue, and the real SSH server (LoopbackSSHServer)
```

Some names are older than what they hold: `SMBStore` and `SMBItem` serve SFTP places and Files app folders too, and `unibrow/SMB/Thumbnails` makes thumbnails for all of them.

## Startup and shared state

### iPhone

`unibrow/App/unibrowApp.swift` makes seven stores and hands them to every screen as environment objects:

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

### Mac

`unibrowMac/App/AppModel.swift` holds what every window shares, and `UnibrowMacApp` hands its parts to each window as environment objects:

| Part | What it holds |
|---|---|
| `MachinesStore` | The same store as on the iPhone |
| `MachineStatusStore` | Which services answer, checked at launch and every half minute while the app is in front |
| `SSHConnectionPool` | One shared SSH connection per machine |
| `FavoriteFoldersStore` | Favorite folders |
| `SSHSnippetsStore` | Snippets and snippet folders: the same store as on the iPhone |
| `TransferQueue` | Every upload and download |
| `EditSessions` | Files open in other apps |
| `DockIconController` | The icon chosen for the Dock |

Each browser window (and each tab, which is a browser window too) has a `BrowserModel` of its own, so two windows can be in two places at once. A terminal tab's shell is a `TerminalModel` it keeps, and so is each shell in a tab's pane under its files, one a machine. A quick action's window has a `QuickActionModel`.

## Core ideas

### One machine, many uses

`Machine` (`Core/Machines/Machine.swift`) is one computer with an optional `smb` service (with its shares) and an optional `ssh` service. Its `places` are each share, plus SFTP. On the iPhone, Files shows machines with places and Terminal shows machines with SSH; Settings → Machines lists them all. On the Mac the sidebar lists every machine's places, and a machine with SSH can have terminals opened on it. `MachineMigration` turned the old separate Files and Terminal connections into machines.

### Whichever address answers

A machine has a list of `addresses`, in the order to try: a home address, then a Tailscale one, say. `machine.host` is the first. `SavedSSHConnection` and `SavedConnection` carry the whole list (`candidateHosts`), and every connect path asks `ReachableAddress` (`Core/Machines/ReachableAddress.swift`) which to use:

- It opens a TCP connection to every address at once (`PortProbe`) and picks the first in the list that answers, waiting on an earlier address until it answers or gives up.
- The answer is remembered per address list and port until `NWPathMonitor` reports a network change. `MachineStatusStore` checks through it too, so the status dots usually leave the answer ready and connecting doesn't wait.
- A failed connect forgets the answer, so the next try checks again.
- A machine with one address skips all of it.

The SSH pool, SMB (`SMBStore.connect(using:)` on the iPhone, `PlaceConnection.openShare` on the Mac), Shortcuts (through its own pool) and the machine form's Test Connection (which tries every address and reports each) all go through it. Direct transfers can't, since the source machine may see the network differently: its check script tries each address in order and reports the one that signed in (`host=`).

Host keys stay per address, but `TOFUHostKeyValidator` takes the machine's other addresses: a first connection to a new address that shows a key already trusted at another of them is trusted without asking.

### One way to read and change files

`RemoteFileSystem` (`Core/RemoteFiles/RemoteFileSystem.swift`) is what the apps need from a server: list a folder, read a byte range, and a few changes (make a folder, write a new file a piece at a time, rename, delete a file, delete an empty folder, set a date). `SMBFileSystem` (AMSMB2) and `SFTPFileSystem` (Citadel) implement it, and so does `LocalFileSystem` for a folder on the device: one picked from the Files app on the iPhone (`FilesAppFoldersStore` keeps a bookmark to each; Files lists them under "Files App"), or the folder a transfer reads from or writes to on the Mac. Everything built on it works for all three:

- browsing (`SMBDirectoryView` on the iPhone, `BrowserModel` on the Mac)
- thumbnails (`ThumbnailLoader`)
- the photo viewer (`ImageGalleryView`)
- Apple's player (`RemoteAssetResourceLoader`)
- VLC (`RemoteFileInputStream`)
- Quick Look (`FilePreviewDownload` on the iPhone, `TemporaryCopy` on the Mac)
- Copy To on the iPhone (`FileTransfer`)
- uploads, downloads, Copy To and deletes on the Mac (`Core/Transfers`)

Paths are built from names (`RemotePath`), never taken whole from what a server sends, and a name with a slash in it or `..` is refused (`RemotePath.isSafeName`), so nothing a server says can point a copy or a delete outside the folder it's working in.

Names going the other way are checked too. `nameForNewItem` gives the name something new should have at the other end, and throws if that end can't hold it:

- **Accented letters** go to SMB and SFTP servers as single characters. A Mac's disk hands names back with the letter and its mark apart, and most servers take the two spellings for different names.
- **A share can't hold** `\ / : * ? " < > |` in a name (`SMBNames`). The backslash matters most: it's what a share puts between folders, so a file a Mac calls `..\..\x` would be written two folders up. Every path sent to a share is checked for one, and anything made there has its whole name checked.
- **A share's listing** has its paths built from the names exactly as the server sent them (`SMBPath.join`). AMSMB2 offers paths of its own, but makes them with file URLs, which respell accented letters the way a Mac's disk does; a server that tells the two apart then has no file by that name.

Dates are checked both ways (`FileDates`). Both libraries stop the app when asked to send a date before 1970, and Citadel one after 2106, so a file with such a date is copied without it. A share's way of saying "no date" comes out of AMSMB2 as a year past 60,000, which is dropped.

### When a share stops answering

Every request to a share goes through `SMBFileSystem.perform`, which works out what a failure says about the connection (`SMBFailure`). AMSMB2 reports everything as a POSIX error number and uses the same ones for a server that hung up as for a file that can't be opened, so:

- **An error that can only be about the connection** marks it lost. Nothing more is sent on it, and callers get `RemoteFileSystemError.lost`. The Mac's browser reconnects once on that, a transfer stops, and the iPhone says the connection was lost.
- **An error that could be either** (the library says "not permitted" for a dropped connection, and "I/O error" for every answer it has no number for) is settled by asking the server to echo. If it answers, the error was about the file.
- **A request that timed out** is still held by the C library underneath, pointing at memory that's been reused since. If its answer turns up while anything else is sent on that connection, closing it included, the answer is written there. So a connection that timed out is never used or closed again; it's kept, idle, until the app quits. Requests that were already waiting on it can't be called back, so this narrows the problem rather than ending it. AMSMB2 has since fixed it at the source (its issue 139), but only after 4.0.3, which is still its newest release. When Unibrow moves to a release with the fix, this rule can go.
- **A write to a connection the server closed** raises a signal that ends the app (SIGPIPE), which the library doesn't guard against. The first SMB connection tells the system to ignore it for the whole app, and the write fails like any other.

### Transfers

`Core/Transfers` is the Mac app's uploads, downloads, copies from one machine to another, and deletes. It only uses `RemoteFileSystem`, so every pairing of SMB, SFTP and a local folder works the same.

- **`CopyEngine`** copies a file or a folder. A file is written under a hidden temporary name next to where it's going (`.name.unibrow-partial`), checked for size, and renamed into place, so a copy that's cancelled or fails never leaves half a file under the real name, and a file being replaced stays as it was until its replacement has fully arrived. Over SFTP the new file has the replaced one's permissions from its first byte. A folder is counted first, then copied; a file in it that can't be copied is noted and the rest carries on, while a lost connection or a cancel stops it. Links to folders and things that aren't files (sockets, pipes) are left out. Copying into a folder that's already there merges: files with the same names are replaced and everything else is left alone. Some finer points:
  - If the connection goes while the old file is being deleted, there's no telling whether it was. The new copy is kept under its temporary name and the error says where it is, since deleting it could leave neither.
  - A name the other end can't hold is refused before anything is sent. In a folder it's noted and the rest carries on.
  - A share lists a link without saying what it leads to, so one listed with nothing in it is looked at first. A link to a folder is left out like any other, and one the server won't open is noted, not copied as an empty file.
  - Two names that differ only in capitals never replace each other in one copy: the second is noted.
  - A name starting with `_` gets `.~` in front for its temporary name, because `._name` is what a Mac calls the file it keeps a file's extras in, and servers set up for Macs hide or refuse those.
- **`TransferJob`** is one upload, download or copy between two servers in the list. It opens its own connections through a `PlaceConnector`, runs the engine, and closes them, so closing a window never stops a transfer. Trying again after a failure or a cancel skips what was already copied. A job can instead be a copy that a machine does by itself (`DirectCopy`, below), which it only starts and watches.
- **`TransferQueue`** runs two jobs at once, in the order they were added. Two jobs writing to the same file, or one inside the other's folder, take turns; capitals are ignored when comparing, since most servers take `A.txt` and `a.txt` for one file. The Mac is kept awake while a job that passes through it is running.
- **`RemoteDelete`** deletes a file, or a folder and everything in it. It reads the folder's own listing to tell links from folders and deletes a link as a link, never what it points at. It stops at the first thing that can't be deleted. On a share, deleting, renaming or moving a link to a folder would act on the folder it leads to and leave the link, so all three refuse one (`checkCanChange`).
- **`DirectCopy`** is one machine copying a file or folder straight to another over SSH, or to another folder of its own, with nothing passing through this device. The work is the shell scripts in `DirectTransferScripts`, which the iPhone's Copy To also uses, run on the machines through a `ShellConnector` (below). `DirectCopy` asks the source whether it can do the copy (`check`), starts it in the background there, and then watches from both ends: the source says whether it's still going, the destination how much has arrived. Some finer points:
  - Every question to a machine has a time limit (`MachineShell.run(_:within:)`), because a connection that has died says nothing for minutes. After a run of unanswered questions the job fails as having lost touch, with the copy remembered, so Try Again picks the same one back up.
  - Stop tells the source to stop and the destination to delete what had arrived. If the source can't be reached, the job doesn't say Stopped: it fails saying the copy may still be going (`DirectCopyError.mayStillBeGoing`).
  - Replacing a folder deletes the one that's there once the new one has arrived, where `CopyEngine` would merge. A file is only replaced when asked to be, and never lands inside a folder of the same name.
  - A folder is sent with `tar`, so links inside it arrive as links, and a stopped copy leaves nothing: trying again starts from the beginning.
- **`ShellConnector`** is to a machine's shell what `PlaceConnector` is to a place: whoever needs one opens their own (`MachineShell`), on the machine's shared SSH connection. In debug builds on the Mac, `MadeUpMachines` stands in for it, for the tests and the window check: each machine is a folder for its home with `sh` run on this Mac, and a script stands in for `ssh` that "signs in" when the other machine's `authorized_keys` lists the key.

How fast SFTP goes is measured by a test against a server on the same Mac (`measuresSpeed`): around 175 MB/s up and 190 MB/s down on the Mac this was written on, so over a network it's the network that sets the pace.

### One SSH connection per machine

`SSHConnectionPool` hands out `SSHLease`s on one connection per machine, at whichever of its addresses answers. Each user opens its own channel on it:

- terminal shells (`SSHSession`)
- SFTP (`SFTPSession` on the iPhone, a window's `PlaceSession` on the Mac)
- Copy To on the iPhone
- transfers on the Mac, each with a channel of its own
- copies a machine does itself, started from the Mac (`ShellConnector`), a channel for each question
- quick actions (`QuickActionRun`)
- Get Info (`MachineInfoLoader`)

The connection closes 20 seconds after the last lease is released. A dead connection is retried once. A shell that ends by itself (`exit`, or the machine going down for a restart) is an ordinary end and not a failure: Citadel throws when it closes a channel the server already closed, which `SSHSession` and `ShellChannel` both take for what it is. Host keys are checked against `SSHKnownHostsStore` on every connect, and every connect path that has a screen uses the same trust prompt (`hostKeyTrustAlert`).

Some things have no screen to ask on, so they refuse a key that isn't already trusted: Shortcuts and Siri (`RunQuickActionIntent`, which opens its own connection and closes it when the command finishes), and transfers on the Mac (`PlaceConnection.openSFTPForTransfer`, and `ShellConnector.ssh` for a copy a machine does itself), which rely on a window, the Copy To sheet, or the getting ready for a direct copy having connected first. Test Connection in the machine form (`SSHConnectionTester`) skips the pool too: it connects, signs in and disconnects.

### A quick action is a terminal

`QuickActionRun` opens a shell in a terminal sized to its sheet on the iPhone, or its window on the Mac (`ShellChannel`), waits for the prompt, and types one line. `QuickActionScript` builds that line and sorts what comes back: the line prints a marker, runs the command, prints another marker with the exit code, and then replaces the shell with a fresh login shell. Only what's between the markers is shown.

The fresh shell is what Open in Terminal carries on in. `QuickActionRun.handOff()` passes the open shell, its connection lease and the screen so far to `SSHSession.adopt(_:)`. On the iPhone, if that machine already has a terminal open, the terminal is shown as it was and the quick action's shell is closed. On the Mac a new terminal opens in a tab and carries on.

From Shortcuts, the same command runs without a terminal and returns plain text.

### Streaming, not downloading

On the iPhone, videos and thumbnails read only the byte ranges they need, through the `RemoteFileSystem`, and full-screen photos are held in memory. Two things are written to disk: encrypted thumbnails, and the file open in Quick Look, which needs a real file and is deleted when it closes. See `docs/PERFORMANCE.md`.

The Mac app doesn't play or show files itself yet. Quick Look and other apps need a real file, so it downloads a copy for them (see below).

## The Mac app

A file browser for the same machines, made to do what a separate SFTP and SMB client would: browse, upload, download, copy from one machine to another, rename, move, delete, and edit files in other apps. It opens terminals on the ones with SSH, with the iPhone's snippets and quick actions. It has no gallery or video player yet.

### Windows

- **Browser windows** (`BrowserWindow`): machines down the side with their places and their terminal, then favorites (`SidebarView`). In the middle, the open folder, as a list (`FileTable`) or as icons (`FileIconView`) with a path bar above and a status bar below, and a terminal pane under them when it's asked for; or a machine's terminal (`TerminalPane`). File → New Window opens another, and File → New Tab (⌘T) a tab showing the same folder, or another shell on the same machine.
- **Tabs** (`BrowserTabs`): browser windows in the Mac's own window tabs. A tab is a whole browser window, sidebar and all, showing one thing: a share, a folder, a terminal. A tab is files or a terminal and stays that way. A Terminal row opens a new tab (unless the tab has nothing in it yet), and so does a place chosen in a terminal tab; places chosen in a tab of files open there, and a ⌘-click opens any row in a new tab, as in Finder. Open in New Tab on a sidebar row, a new terminal, and Open in Terminal from a quick action open one next to the browser window in front.
- **Transfers** (`TransfersWindow`, ⌥⌘L): every upload, download and copy with its progress, and Stop, Try Again and Show in Finder.
- **Quick action windows** (`QuickActionWindow`): one command running on one machine, and what it printed.
- **Settings** (`SettingsView`): importing a backup made on the iPhone, how the terminal looks, snippets, the menu bar, the app's icon, and the SSH server keys trusted so far.
- **The menu bar** (`MenuBarMenu`, a `MenuBarExtra`): commands and quick actions of your own, then Open Unibrow, Transfers, Settings and Quit. Not a window, but it can open them.

### A window's model

`BrowserModel` is one window: where it is, what's listed, and everything that can be done there. It keeps one connection open for browsing (`PlaceSession`). Anything that takes a while (a transfer, a delete, a copy for Quick Look) opens a connection of its own through the session's `PlaceConnector`, so the window stays quick and can be closed.

- **List or icons.** View → as Icons (⌘1) and as List (⌘2), or the switch in the toolbar. Each window has its own, and a new one starts with the last chosen (`mac_view_style`). The two views share what they do the same way (`FileListActions`): dragging out, taking drops, and the right-click menu. Icons have no column headers, so View → Sort By sorts either. There are no thumbnails yet: a picture shows its kind's icon, as in the list.
- **Passwords** come from the Keychain. A machine without one, as after importing a backup, asks the first time (`PasswordSheet`) and saves what's typed unless told not to.
- **Uploads** go to the queue. A name that's already there asks first: Replace (Merge for a folder), Keep Both or Skip.
- **Downloads** go to the Downloads folder, or wherever Download To… says. A name that's taken gets a number; a download never replaces anything.
- **Copy To…** copies what's selected to a folder in any place, on this machine or another. Its sheet (`CopyToSheet`) is a small browser of its own: a second `BrowserModel` that isn't a window, so it connects, asks for passwords and server keys, and reads folders the way a window does. Copy Here closes it and queues one `TransferJob` for each thing selected, from the window's place to the chosen one, so the files pass through the Mac and carry on whatever the windows do next. A name that's already there asks first, as an upload does. Something copied into the folder it's already in gets a number in its name without asking, and a folder can't be copied into itself.
- **Copying directly.** When the machine the things are on has SSH, the sheet has a menu for how to copy: Through This Mac, or Directly from that machine, which is remembered for next time (`mac_copy_directly`; it starts as Through This Mac). Directly queues `TransferJob`s that are `DirectCopy`s. Getting them ready is where everything that needs a person happens (`BrowserModel.queueDirectly`), since a job in the queue has nobody to ask:
  - It connects to both machines over SSH, asking for a password or about a server's key the way a window does, and makes sure each can run the scripts.
  - It works out where the two folders are on the machines' own disks. Over SFTP that's the path itself. A share is somewhere only the machine knows, so the machine is asked (`findShare`), and the answer is checked by looking there for the names the folder shows over SMB (`DirectCopy.look`). A folder that checks out is remembered on the share (`localPath`); one that doesn't, or a machine that can't say, asks the person.
  - If the source can't sign in to the destination yet, it says what setting up a key would change and asks first (see `docs/SECURITY.md`).
  - Whenever directly can't be done, it says why and offers Copy Through This Mac in its place.
- **Dragging to Finder** uses a file promise (`NSFilePromiseProvider`). The download is put together in the app's temporary space and moved to where it was dropped once it's whole (`TransferJob.finishing`), so Finder never shows half a file.
- **Dropping from Finder** uploads, into the folder under the pointer or else the open one. Dragging rows onto a folder in the same list moves them on the server.
- **Deleting** asks first. Servers have no Trash.
- **Quick Look** (Space) gets a copy of the file, up to 1 GB. It's how the Mac app shows photos and videos too, so every kind of file is handed over, but what would open as a web page (HTML, SVG, a saved page, a link file) gets `.txt` on its name first and is shown as text (`FilePreview`).

### The terminal

A terminal is a shell on one machine (`SSHSession`, the same as the iPhone's), shown by SwiftTerm's AppKit view (`TerminalSurface`) in a browser tab of its own, or in a pane under a tab's files (`TerminalPane` for both). A machine can have as many as you like: each is its own channel on the machine's one connection.

- **In the sidebar.** Every machine with SSH has a Terminal row under its places; one with no places is a single row that opens its terminal. Choosing it always opens a new shell in a new tab, in the open folder when the files showing are on that machine; only a tab with nothing in it yet becomes the terminal itself. The sidebar's selection goes back to what the tab shows (`BrowserModel.shownItem`). The row's icon is filled while the tab, or its pane, has a shell open there.
- **Another shell** on the same machine is another tab: New Terminal in the toolbar or the Terminal menu (⌃⌘T), the Terminal row again, or ⌘T with a terminal showing. The toolbar's Terminal button in a folder opens one in that folder, in a new tab; its menu shows the pane instead.
- **The pane under the files** (⌘J, Terminal → Show Terminal Pane). It's a shell on the machine whose files are showing, which starts in the open folder and takes the keyboard. ⌘J again hides it and keeps the shell. Each machine has its own (`BrowserModel.paneTerminals`): going to another machine's files hides the pane, and coming back shows the same `TerminalView` with what was on its screen (output that arrived meanwhile was held by the session and comes after), without taking the keyboard. Its bar types the way to the folder showing (Go to This Folder), moves it to a tab, hides it, and closes the shell. A shell that ends by itself (`exit`) closes the pane; one that failed stays to say why, with a Reconnect button that Return doesn't press, since Return belongs to the files. The line above it can be dragged, and its height is remembered (`mac_terminal_pane_height`).
- **Moving a pane to a tab** (Move to New Tab, Terminal → Move Terminal Pane to New Tab) keeps the shell, its connection and its view. The browser window lets go of it, `AppModel.handOver` holds it, and the tab (`BrowserTab.Opening.moved`) takes it once the view has left the old window. A coordinator letting go of a view only cuts off the output if it's still the one the output goes to (`TerminalSurface.Coordinator.owners`), so the old window can't cut off the new one.
- **Opening a tab.** Tabs are a `WindowGroup` that takes a value (`BrowserTab`): what to show, and a number of its own so the same thing can be asked for twice. A new terminal's `TerminalRequest` has a number too, and what it should start with is left under that number (`AppModel.leave(_:for:)`): a line to type once the shell is ready, or a quick action's shell to carry on in. The tab joins the browser window that was in front when it was asked for (`BrowserTabs.arrived`, with `addTabbedWindow`); with none, it's a window of its own. Tabs aren't opened again at the next launch, since a connection isn't there to come back to; quick action windows aren't either.
- **Asking from elsewhere.** The menu bar and the window check ask for a window through `AppModel.requestWindow`, which every browser window hears. The first that's showing takes the request (`WindowRequest.isTaken`), so only one answers even though the tab it opens is a browser window that starts listening too.
- **Starting in a folder.** From a browser window a terminal starts in the open folder, by typing `cd` and the folder's path, quoted so nothing in a name is read as a command (`TerminalWindows.changeFolder`). Over SFTP that's the path itself. In a share it's only done when where the share is on the machine's own disk is known (`localPath`, which copying directly finds out).
- **Signing in** is the same as for files: the SSH password from the Keychain, asked for when there isn't one or it's turned down (`PasswordSheet`), and the same question about a server's key (`hostKeyTrustAlert`). `TerminalModel` holds what a terminal needs for that and which state it's in.
- **Ending.** Disconnect, `exit`, or the connection going each leave what was printed in view with a bar under it to reconnect. Closing the window or tab ends its shells without asking, and so does deleting the machine or turning its SSH off. Quitting asks first while any terminal has a shell open or a quick action is running.
- **Keys meant for files stay off.** In a terminal tab, and while the pane has the keyboard, the File, View and Go menus' file commands are turned off (`BrowserCommands.browser`, from `BrowserModel.keyboardTerminal`), so ⌘⌫, ⌘D, ⌘O and the like never act on files while the typing goes to a shell. The terminal's view says when it gets and loses the keyboard (`ShellTerminalView.onFocus`, through `TerminalModel.hasKeyboard`). A terminal tab's toolbar has the terminal's buttons instead of the files'.
- **What a machine can't do through it** is in `docs/SECURITY.md`: `TerminalView.lockDown()` and `TerminalLinks` hold the rules.
- **Snippets** are the iPhone's (`SSHSnippetsStore`, in `Core/`): folders, a folder for one machine or for all, run immediately or only typed. The toolbar with a terminal showing and the Terminal menu list the ones for its machine; Settings → Snippets edits them (`SnippetEditor`, `SnippetFolderEditor`).
- **Quick actions** run in a window of their own (`QuickActionModel` over the shared `QuickActionRun`), which shows what the command printed in a terminal that only shows: nothing typed, pasted or clicked there reaches the machine (`OutputTerminalView`). They're in a machine's right-click menu, its Terminal row's, and the Terminal menu. Open in Terminal opens a tab that carries on in the command's shell. One that's only typed opens a terminal tab and types it there.
- **How it looks** is in Settings → Terminal: the same themes and text settings as the iPhone's (`AppTheme` and `TerminalPreferences`, in `Core/`). On the Mac a theme colors the terminal and nothing else (`terminal_theme`), and a machine can have one of its own. Option types what the keyboard layout puts behind each key unless Use Option as Meta is on.
- **The Terminal menu's shortcuts** (Show Terminal Pane ⌘J, Find ⌘F, Find Next ⌘G, Clear Scrollback ⌘K, text size ⌘+, ⌘- and ⌘0) are in no other menu, and have to stay that way. macOS acts on the first item in the menu bar that has a shortcut and, when that item is turned off, on nothing (tried on macOS 27), so a second item with the same shortcut would never be reached. With a folder showing and the keyboard in the files they're turned off (⌘J aside), and those keys do nothing there.
- **The Mac's own Terminal** is still a choice in a machine's menu (Open in the Mac's Terminal), which hands it an `ssh://` link.

### The menu bar

Settings → Menu Bar chooses where the app shows itself and which commands are in its menu in the menu bar. Its icon is Browski's silhouette (`MenuBarIcon`, a template image so the menu bar colours it), made from the icon artwork by `scripts/menu-bar-icon.swift`.

- **Dock, menu bar or both** (`AppPresence`, `mac_show_in`, starting as the Dock). With the menu bar only, the Dock icon still comes back while any window is open, minimized ones too: an app without one (`.accessory`) has no menus at the top of the screen, so the Terminal menu's keys, View → as Icons and ⌘-Tab wouldn't work. It goes again when the last window closes. Closing every window never quits the app, as before. Taking the icon out of the menu bar (⌘-dragging it away) chooses the Dock only. Open at Login is the Mac's own login item (`SMAppService.mainApp`).
- **The scene reads the setting with `@AppStorage`**, not by watching `AppPresence`. With `UnibrowMacApp` watching an object for the `MenuBarExtra`'s `isInserted`, opening a window crashed SwiftUI (a stack overflow while it rebuilt the menus, on macOS 27); the window check caught it.
- **Items** (`MenuBarItem`, in `MenuBarItemsStore`, `menu_bar_items`) are the Mac's own: backups don't carry them, so nothing imported becomes something that runs on this Mac. An item is an action, or a switch with a command to turn it on, one to turn it off, and an optional check: it's on when the check ends with exit code 0. Without a check, a switch's checkmark is what Unibrow last did (`menu_bar_switches`). A check runs each time the menu opens (at most every two seconds), after each run, and at launch. The menu is SwiftUI's, so the app can't be told it's opening; `MenuBarModel` watches `NSMenu.didBeginTrackingNotification` for a menu with no menu above it that ends with Quit Unibrow (`MenuBarMenu.isOurs`).
- **On a machine** an item runs the way a quick action does (`QuickActionRun`, in the login shell, on the shared connection), with no window and `answeringPasswords` on: the line it types exports `SUDO_PROMPT` as a marker of its own (`QuickActionScript.passwordMarker`), so `sudo` prints that instead of its prompt. The parser counts each one and leaves it out of the output, and `MenuBarModel` asks for the password in an alert (`MenuBarAlerts`) and types it at the prompt. More than one prompt in a run means the last password was wrong. It's never saved. A machine with no saved SSH password asks for that first, with Remember in Keychain on. A new or changed server key is turned down, as for transfers, since there's no window to show it in. A check asks nothing: one that gets a password prompt is stopped and the checkmark stays as it was. Choosing a running item again stops it.
- **On this Mac** an item runs a script from the app's scripts folder (`MenuBarScripts`, `~/Library/Application Scripts/com.joeyscarim.unibrow/`) with `NSUserUnixTask`, which runs it outside the sandbox, as you. The sandbox won't let the app start `sudo` itself (it's refused with "Operation not permitted"), but a script there can. The app can list and run what's in the folder and can't write to it, so it can't make the folder either: until you have, Settings and Show in Finder give the `mkdir` line to make it. The item's arguments are split into words (`ShellWords`) and handed to the script as they are, nothing expanded. It has no terminal, so `sudo` in it needs a rule in `/etc/sudoers.d`. Its `PATH` is the one the app was started with, only the system's folders when that was Finder or the Dock. Its standard input is `/dev/null`, opened as a file: `FileHandle.nullDevice` can't be sent to the helper that runs it, and `NSUserUnixTask` throws. A script that's running can't be stopped: macOS gives no way to.
- **Quick actions** go in the menu one by one, from Add a Quick Action… (`MenuBarQuickActionEditor`), each on the machine chosen for it there; one whose snippet folder is for a machine runs on that one. The item keeps only the snippet's ID and the machine (`MenuBarItem.quickActionID`), so its name and command are the snippet's as they are when it's shown or run, and it's listed with the other items, in their order. It runs the way a machine's command does: quietly, with `sudo` asking for its password. One that's only typed opens a terminal with it at the prompt instead. One whose snippet was deleted or is no longer a quick action is left out of the menu, and says so in Settings.
- **What it came to** is the line above Open Unibrow ("worked at 14:02"). A run that fails shows an alert with why and the end of what it printed, with Copy Output. Cancelling a password says nothing.

### Files open in other apps

Open and Open With download a copy into the app's temporary space and hand it to the other app (`EditSessions`). The copy is checked once a second, and once a save has settled it's uploaded over the file on the server, through the queue like any upload. If the server's file changed since it was opened, nothing is uploaded until you choose Replace Server Copy. Done stops watching and deletes the copy.

### Temporary files

Copies made for Quick Look, for other apps and for drags to Finder live in a folder made for each launch (`TemporaryFiles`, `tmp/Unibrow-<UUID>/`), so two copies of the app running at once never delete each other's. Each is deleted when it's done with, the whole folder when the app quits, and anything a crash left behind at the next launch.

### The sandbox

The Mac app runs in the App Sandbox (`Config/UnibrowMac.entitlements`). It can make outgoing network connections, read and write the files and folders you pick in a panel or drag in, and write to your Downloads folder. It can't read anything else in your home folder. The Dock tile plug-in is the one piece that runs outside it, in the Dock's helper, which is why it does so little (see The app icon below, and `docs/SECURITY.md`).

A Release build is signed with those entitlements and no others. Xcode adds one more to builds signed for development, which lets a debugger attach (`get-task-allow`); the Release configuration turns that off (`CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`), so the copy in `/Applications` can't have its memory read by another program. Debug builds keep it.

One limit follows from that: the app can start another app at a path only where the sandbox can see it, which leaves out apps kept in your home folder. So Open With lists the apps it can start, opens the default app through the Mac itself (which works wherever the app is), and has Other… for the rest.

Another: nothing the app starts itself can use `sudo`, and it can't run a program it wrote. Scripts of yours for the menu bar run from the folder macOS keeps for the app's scripts instead, outside the sandbox (see The menu bar above).

### The app icon

Settings → App Icon offers the icons in `MacAppIcon` (`unibrowMacIcons/`): Forest, which is the app's own, and Ember, Violet and the Cyclops. macOS has no way for an app to change the icon Finder shows, so the choice lives in the Dock, in two halves:

- **While the app is open**, `DockIconController` draws the icon on the app's own Dock tile (`NSApp.applicationIconImage`).
- **While it's closed**, the Dock draws the tile, and asks the Dock tile plug-in how (`DockTilePlugIn` in `unibrowDockTile/`). The Dock loads the plug-in into a helper program of its own when Unibrow's tile appears, at login for one kept in the Dock.

The two are separate programs, and the app is sandboxed, so they talk through notifications that carry nothing but an icon's name (`DockIconMessages`): the app says which icon is chosen whenever that changes and each time it starts, and the plug-in asks when the Dock loads it. The plug-in can't read the app's settings, which are in its container, so it remembers the name in a settings file of its own. That's what it reads at login, before the app has run.

Finder and Spotlight always show Forest. The pictures are made from the iPhone app's icons by `make mac-icon`; to offer another, add its name to `MAC_ICON_CHOICES` in the Makefile and a case to `MacAppIcon`.

### Demo machines and the window check

Debug builds can run without a server. `-UnibrowDemo YES` lists made-up machines whose files are folders in the app's temporary space (`DemoContent`), with snippets of their own, kept apart from the real ones. `make mac-check` goes further (`WindowCheck` in `DemoMode.swift`): the app works its own windows through browsing, the icon view, transfers, copying from one machine to another (through the Mac, and directly, with `MadeUpMachines` standing in for the machines' SSH), renaming, moving, deleting, Quick Look, editing and choosing an icon, checks what happened each time, prints a report and quits. Its windows stay invisible while it runs. It's the real, sandboxed build, so it also shows that the app can upload a file it's been handed from outside its own space and download into a folder it's been handed, which is how the sandbox treats files picked in a panel or dropped from Finder. `CHECK_SYSTEM=1 make mac-check` also tries the Downloads folder and the Keychain, with a file and an item made for the purpose and removed again.

The demo machines have nothing to open a terminal on, and their made-up addresses are never dialed, so on its own the check only covers what the terminal and quick action windows say then, the snippet editors and Settings. `make mac-check-servers` gives it a real shell: the script starts its own copy of this Mac's `sshd`, the same way the tests do (below), and hands the app where it is and a key made for the run. The check then opens terminals and quick actions on it: the question about its key, typing, snippets, what a program may and may not do to the Mac, settings reaching an open terminal, find, disconnecting and reconnecting, starting in a folder, a quick action's output and exit code, carrying on in a terminal, terminal tabs from the sidebar, the pane under the files (typing, going to the folder, kept while another machine shows, hidden and shown, moved to a tab with its screen, closing when its shell exits), and connections closing with their windows.

The menu bar is checked too: its tab in Settings and the editor, which menus count as its own, the Dock and menu bar choices, and items that run. For scripts, `scripts/mac.sh` puts two of its own in the app's scripts folder before the check (making the folder if it isn't there) and removes them after: one that turns a switch on and off in a file in the build folder, prints its arguments, fails on purpose and starts `sudo -n`, and one that isn't executable. With the server, items on a machine run against it: a pretend `sudo` that asks the way `sudo` does gets a wrong password and then the right one, a cancelled password, a switch with a check, a check that would ask for a password, and a server whose key isn't trusted. Questions and failures go to the check instead of alerts.

None of this is in a Release build.

## Where things are saved

### iPhone

| What | Where |
|---|---|
| Machines, snippets, favorites, settings | UserDefaults (`@AppStorage` for most settings) |
| Files app folders | UserDefaults, as bookmarks that only work on this iPhone |
| Trusted host keys | UserDefaults (`ssh_known_hosts`) |
| Passwords | Keychain, `machine|<id>|smb` and `machine|<id>|ssh` |
| Thumbnails | Encrypted files in Caches (`ProtectedFileStorage`) |
| File open in Quick Look | `tmp/Previews/`, deleted when it closes |
| Backups | A JSON file you export (`AppBackup`); no passwords |

### Mac

Everything the app keeps is inside its sandbox container (`~/Library/Containers/`), apart from passwords and the name of the chosen Dock icon.

| What | Where |
|---|---|
| Machines, favorites, snippets, settings | UserDefaults, in the container |
| Trusted host keys | UserDefaults (`ssh_known_hosts`) |
| Passwords | Keychain, the same items as on the iPhone. One typed with Remember off is kept in memory until the app quits |
| Copies for Quick Look, other apps and drags | `tmp/Unibrow-<UUID>/` in the container, deleted as described above |
| Downloads | Your Downloads folder, or the folder you pick |
| The chosen Dock icon | Its name, in the app's UserDefaults and in the plug-in's own (`~/Library/Preferences/com.joeyscarim.unibrow.DockTile.plist`) |

The two apps don't sync. A backup file from the iPhone brings machines, favorites and snippets to the Mac (Settings → General → Import a Backup…); the iPhone's settings in it are left out, and passwords are never in one.

Details are in `docs/SECURITY.md`.

## Packages

All of these come in through Swift Package Manager:

- **AMSMB2:** SMB. Both apps.
- **Citadel:** SSH and SFTP. It uses a fork of SwiftNIO SSH (`Wellz26/swift-nio-ssh`) and SwiftNIO. Both apps.
- **SwiftTerm:** the terminal emulator. Both apps.
- **VLCKit:** videos Apple's player can't play. iPhone only.

Versions and licenses are in `OpenSourcePackagesView`.

## Building and testing

- `make debug` / `make release` build, install and launch on a connected iPhone (`scripts/install-device.sh`).
- `scripts/testflight.sh` archives and uploads to TestFlight.
- `make mac` builds the Mac app and opens it from the build folder. `make mac-install` builds a Release copy, puts it in `/Applications` and opens it (`scripts/mac.sh`).
- `make mac-check` runs the window check described above, and `make mac-check-servers` runs it with a shell for the terminal.
- `make test` runs `CoreTests`, which need nothing but this Mac's disk. `make test-servers` adds the ones that talk to a real SSH server (`scripts/test.sh`): the tests start their own copies of this Mac's `sshd`, listening only on `127.0.0.1` at spare ports with keys made for the run, serving temporary folders. Your own SSH settings and keys aren't read or changed: the tests of one machine sending to another give each server a home folder of its own, and an `ssh` that reads nothing of yours.
- `make mac-icon` remakes the Mac app's icon, and the ones to choose from, out of the iPhone's (`scripts/mac-icon.swift`).
- Signing lives in `Config/Signing.local.xcconfig`, which is git-ignored; `Config/Signing.example.xcconfig` shows the format.

What the tests cover is the code that can lose data or let a server reach further than it should: copying, replacing, cancelling part-way, losing the connection in the middle of a replace, deleting, names a server shouldn't send and names a share can't hold, links on shares, dates the protocols can't carry, which files Quick Look is given as text, and one machine sending to another: setting up the key, names that are taken, odd names, stopping part-way, and a machine that stops answering (`DirectCopyTests` with made-up machines, `DirectCopyServerTests` with two real SSH servers). The terminal's shared half is tested too: the line a quick action types and how its output is sorted, password prompts included (`QuickActionScriptTests`), how a menu bar item's arguments are split (`ShellWordsTests`), the snippets store (`SnippetsStoreTests`), and, against a real SSH server, a shell that's typed into, resized, ended and reconnected, a key that has to be asked about, a sign-in that's refused, and a quick action's output, exit code, stopping, carrying on in a terminal, and answering a password prompt (`TerminalServerTests`). The rules `SMBFileSystem` follows are tested on their own (`SMBRulesTests`): which errors mean the connection has gone, which names are allowed, how paths are built. But there are no tests against a real SMB server yet, so `SMBFileSystem` itself has only ever been tried by hand. There are none for the screens of either app beyond the Mac's window check. `PasswordStore` has an in-memory version (`InMemoryPasswordStore`) ready for tests of the stores.

## Docs

| File | What it covers |
|---|---|
| `docs/SECURITY.md` | Threat model and data handling |
| `docs/PERFORMANCE.md` | How it stays fast |
| `docs/ARCHITECTURE.md` | This page |

Security, Performance and Architecture each have a plain-language page in the iPhone app at Settings → About → Guides, under How Unibrow Works. The roadmap is there too (`RoadmapView`).
