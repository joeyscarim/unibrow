# Privacy & Security

Unibrow is designed as a **local-first** file browser and terminal. Files on your machines go directly between them and your iPhone or Mac, over SMB or SSH. There is no cloud backend, analytics SDK, or third-party file relay. Folders you add from the Files app (iCloud Drive, other apps) are read through iOS instead; see [Files app folders](#files-app-folders).

Most of this page is about the iPhone app. The Mac app connects the same way with the same code, and what's different about it is in [The Mac app](#the-mac-app).

The iPhone app has a plain-language version of this page at Settings → About → Guides → How Unibrow Works → Security (`unibrow/Features/Settings/SecurityView.swift`). Keep the two in step.

```
┌─────────────┐   SMB (optional SMB3 encryption)       ┌─────────────┐
│   unibrow   │ ◄────────────────────────────────────► │  Your NAS   │
│ (iOS, Mac)  │   SSH and SFTP (always encrypted)      │  / server   │
└─────────────┘                                        └─────────────┘
       │
       ▼
 Local only: Keychain · encrypted thumbnail cache (iPhone)
```

---

## Network security

### Direct SMB connection

- File listings, thumbnails, images, and videos are fetched over **SMB2/3** using [AMSMB2](https://github.com/amosavian/AMSMB2) (libsmb2).
- The app talks **only** to servers you configure. No other network endpoints are used for file access.
- **A share that stops answering is let go of.** The SMB library keeps a request it has given up waiting on, and would write a late answer into memory that's been reused since. So once a request times out, Unibrow sends nothing more on that connection and doesn't close it either: it's left idle until the app quits. The Mac's windows open a new one themselves; on the iPhone, go back to the list of machines and open it again. Requests that were already waiting on the old connection can't be called back, so this makes the problem much less likely, not impossible. The library has fixed it since 4.0.3, its newest release, and this rule goes when Unibrow moves to a release with the fix.
- **A server that hangs up can't end the app.** Writing to a closed connection raises a signal (SIGPIPE) the SMB library doesn't guard against. Unibrow ignores it for the whole app, so the write fails like any other.
- **AirPlay** is an exception, and it's off unless you turn it on in Settings → Files → Video Player. With it on, Apple's player can send the video you're watching to the TV or receiver you pick. iOS handles that connection.

### SSH and SFTP

The terminal, SFTP browsing in Files, and Copy To use SSH via [Citadel](https://github.com/orlandos-nl/Citadel). SSH is always encrypted.

- **Host keys** are trusted on first use: the first connection to a `host:port` shows the server's key fingerprint to accept. Accepted keys are kept in UserDefaults (`ssh_known_hosts`; they're public). A changed key shows a warning, and the app connects only if you choose **Trust New Key**. Settings → Terminal → Known Hosts lists each trusted key with its fingerprint and the command to check it on the machine, and can forget one or all of them.
- **Several addresses.** Keys are still kept per address. The first connection to a machine's new address is trusted without asking only if the server proves it holds a key you already trusted at another of that machine's addresses, which means it's the same machine. A new address showing any other key asks as usual, and a key that changed at an address always warns.
- **One connection per machine** is shared by Terminal, Files, Copy To and quick actions, and closes 20 seconds after the last one stops using it.
- **What machines can't do to the phone.** A program in the terminal can't read or change the iPhone's clipboard (OSC 52 requests are ignored), and tapping a link in its output does nothing.
- **Get Info** on a machine with SSH runs a short script there to read its system details (OS, model, CPU, memory, uptime, disks). It changes nothing on the machine, and the details aren't saved on the phone.

### Quick actions

A quick action runs its saved command on the machine as your user, in the same login shell the Terminal tab opens.

- **The shell stays open** at a prompt after the command, so Open in Terminal can carry on in it. Closing the sheet closes it, and so does Stop, which ends the command too. A command that detaches itself, such as one started with `nohup … &`, keeps running.
- **Shell history.** Unibrow types one line to run the command, with the command in base64, and keeps that line out of the shell's history file. A shell set up to save each line the moment it's entered may still record it.
- **Output** is kept in memory until the sheet closes. It isn't saved on the phone.

Quick actions run from Shortcuts and Siri work differently; see [Shortcuts and Siri](#shortcuts-and-siri).

### Status checks

The status dots in Files, Terminal and Settings → Machines show whether each service is up by opening a TCP connection to its port (445 for SMB, the SSH port for SSH) and closing it. A machine with several addresses is checked at each of them, and connecting uses the first in its list that answers. It doesn't sign in or send anything.

### Optional SMB3 encryption

Each machine with file sharing has an **SMB3 Encryption** switch, which covers all its shares.

When enabled, the app calls `connectShare(encrypted: true)`, which requests **SMB3 sealing** (payload encryption on the wire). If the server does not support it, the connection fails rather than silently falling back to unencrypted SMB3 data transfer.

When disabled, SMB traffic on your LAN is not encrypted at the SMB layer (credentials still use SMB authentication mechanisms).

**Recommendation:** Enable SMB3 encryption for connections over untrusted networks. On a trusted home LAN, leaving it off is a common tradeoff for compatibility.

### Direct transfers (Copy To)

When the machine a file is on has SSH, Copy To runs the copy **on that machine**: it signs in to the destination with `ssh` and sends the file there, without the file passing through the phone. The phone only starts it and checks progress, over the SSH logins you've already saved.

- **Keys.** If the source machine can't already sign in to the destination, Copy To offers to set it up. Only when you tap **Set Up and Copy Directly**, it creates a key on the source machine at `~/.ssh/unibrow_transfers_ed25519` (no passphrase, so it can run unattended) and adds its public half to `~/.ssh/authorized_keys` on the destination, with the comment `unibrow transfers from <machine>`. The private key never leaves the source machine and is never on the phone. To undo it, delete that line from `authorized_keys` (and the key files on the source).
- **What the key allows.** It's a normal SSH key for your user on the destination, not restricted to file copies, so anyone with access to your user on the source machine can also sign in to the destination. Only set it up between machines you trust equally.
- **Host keys.** The first time the source machine connects to a destination, it accepts and remembers the destination's host key (`StrictHostKeyChecking=accept-new`). After that, a changed key stops the transfer. A destination with several addresses is tried at each in order, and each address's key is remembered separately on the source.
- **Leftovers.** A transfer's log and status live in `~/.cache/unibrow-transfers` on the source machine, removed when the phone sees it finish and cleared after 7 days otherwise. Half-sent files and folders are hidden (`.name.unibrow-partial`) and deleted if the copy doesn't finish.
- **Replacing a folder.** Choosing Replace when copying a folder deletes the existing folder at the destination, and everything in it, once the new copy has fully arrived.

---

## Credential storage

### Passwords → Keychain

Machine passwords (file sharing and SSH) are stored in the iOS **Keychain** under service ID **`com.joeyscarim.unibrow`**, not in plaintext in app preferences.

One caveat: very early builds kept SMB passwords inline in the app's settings (`saved_connections`). Migration copies them to the Keychain but leaves that old entry in place, so on a device that ran those builds the old password is still there.

- Keyed by machine and service: `machine|<id>|smb` and `machine|<id>|ssh`
- Saved when you save a machine with a new or changed password
- Loaded when connecting

Machine details (name, address, shares, usernames, ports, encryption preference) are stored in **UserDefaults** without passwords.

Before machines were introduced, passwords were keyed by `host|share|username` (Files) and `ssh|<id>` (Terminal). Migration copies each one to the machine's own item and reads it back to check it; the old item stays as a fallback until the machine gets a new password, turns that service off or is deleted.

### What you should know

- Passwords use Keychain accessibility **`WhenUnlocked`** (available while the device is unlocked).
- They aren't synced through iCloud Keychain, but they can move to a new iPhone in an **encrypted device backup**, as iOS allows for `WhenUnlocked` items. The thumbnail cache key can't.
- **Snippets aren't secret storage.** Commands are saved as plain text in the app's settings and in Unibrow's backup files, so don't put passwords or tokens in them.
- Deleting a machine, or turning off its file sharing or SSH, removes the matching Keychain passwords.

---

## Thumbnail cache

Thumbnails are downsampled to **480px** max and cached on disk to avoid downloading them again.

Video thumbnails are made by reading only the byte ranges AVFoundation (or VLC, for WebM, MKV and the like) needs, in memory. No video data is written to disk for them.

### Encryption at rest

Disk cache files are **not plain JPEGs**. Each cached thumbnail is:

1. Downsampled to a small JPEG (PNG if it has transparency) in memory
2. Encrypted with **AES-256-GCM** (CryptoKit)
3. Written as a `.thumb` file under `Library/Caches/ThumbnailCache/`, named with a **SHA-256 hash** of its cache key, so the name doesn't reveal which file it's for

Older builds named cache files with the key in base64, which showed the file's path, and early ones wrote plain JPEGs. That old `SMBThumbnailCache/` folder is deleted when the app launches.

### The encryption key

On **first use**, the app:

1. Generates a random 256-bit AES key (CryptoKit `SymmetricKey`)
2. Stores it in the Keychain under service **`com.joeyscarim.unibrow`** (account: `thumbnail-cache-encryption-key`)
3. Reuses that key until you **clear the thumbnail cache**, which deletes the key too

The key is:

- **Generated by the app** — not hardcoded, not derived from any of your passwords
- **Per install** — `WhenUnlockedThisDeviceOnly`, not synced via iCloud Keychain
- **Automatic** — users never see or manage it
- **One key at a time** — clear cache removes cached files **and** the Keychain key; the next thumbnail generates a fresh key (not a pile of old keys)
- **Held in memory while the app runs** — after the first Keychain read, so loading a folder of cached thumbnails doesn't make one Keychain call per thumbnail. Clearing the cache drops the in-memory copy too

### Cache file identity

Each cached thumbnail is keyed by the **place** it's in (a share, a machine's SFTP, or a Files app folder), its path, and its size, then hashed for the file name. Two different servers with the same path will not share a cache entry.

### File protection

The thumbnail cache directory uses iOS **Data Protection** class **`.complete`**: files are inaccessible when the device is locked.

### In memory

While browsing, decrypted thumbnails (and the cache key) also live in memory for performance. This is expected for any image UI and is only present while the app is running.

---

## Video playback

Videos are **streamed** from the server; nothing is written to disk.

- **Apple's player** reads through `RemoteAssetResourceLoader`: AVFoundation asks for byte ranges and the app reads them over the open SMB or SFTP connection, keeping recent blocks in memory. With AirPlay, the video also goes to the TV or receiver you pick.
- **VLC** reads through `RemoteFileInputStream`, which streams the file and keeps only the last ~16 MB in memory.

Earlier versions downloaded the whole video to `tmp/SMBTempVideos/` first. Leftovers from those versions are still **swept on app launch**.

---

## Full-size images

Opening an image in the gallery downloads the **entire file into memory** (`Data` → `UIImage`). No persistent temp file is written for images.

- **Disk:** No full-size copy left behind after you close the gallery
- **Memory:** Full resolution is held in RAM while viewing (and may remain briefly until released)

---

## Other files (Quick Look)

PDFs, text, code, Office and iWork documents, audio, and photo formats the gallery doesn't show open in Apple's Quick Look. Quick Look needs a real file, so these are the one kind of file that is **written to the phone**, briefly:

- **Where:** a new folder per file under `tmp/Previews/`, with `.complete` file protection, so it can't be read while the phone is locked
- **How long:** deleted as soon as the preview closes; anything left behind (for example if the app quit while a preview was open) is deleted on the next launch
- **Safe names:** slashes, colons and `.`/`..` are removed from the server's file name, so a file can't be named to land outside its folder
- **No web content runs:** HTML, XHTML and SVG files are shown as their source text, never rendered, so a file from a server can't run scripts or load anything from the internet
- **Files with no known type** (`Makefile`, `.bashrc`, `app.conf`) are only shown if their first 4 KB is valid UTF-8 with no NUL bytes, and only up to 20 MB
- **Space:** a file isn't downloaded if it would leave less than 200 MB free

Quick Look's **share button is removed**: Apple's preview is embedded in Unibrow's own screen, so its share and markup buttons aren't shown. Files from your machines only leave the phone through Copy To. Text you select can still be copied, and screenshots work as usual.

---

## Files app folders

Folders you add from the Files app can be in iCloud Drive, on the iPhone, or in another app's storage.

- **Only what you pick:** iOS lets the app into the folders you choose and nothing else. It keeps a bookmark to each in UserDefaults, so it can open them again without asking.
- **Not over your own network:** opening a file that isn't on the phone yet makes iOS, or the app that owns the folder, download it from that service. Unibrow isn't part of that connection.
- **Same handling after that:** thumbnails, videos, photos and Quick Look work as described above.
- **Not in backups:** the bookmarks only work on this iPhone, so Unibrow's backup files leave them out.

---

## Shortcuts and Siri

Quick actions can be run from the Shortcuts app and Siri (**Run Quick Action**). The intent runs in the app, without opening it, on its own SSH connection that closes when the command finishes.

- **Only quick actions:** only snippets marked as quick actions, and set to run rather than type, are offered. The command is always the saved one; a shortcut can't pass its own command or change it. This is checked again when it runs, so an old shortcut can't run a snippet that has since stopped being a quick action.
- **Unlocked only:** the intent requires authentication, so it can't run from the Lock Screen; Siri asks you to unlock first. Passwords are `WhenUnlocked` in the Keychain anyway.
- **Known machines only:** a new or changed host key is **refused**, never trusted, because there's no screen to check the fingerprint on. Connect once in the app to trust a machine.
- **Machine stays fixed:** a quick action in a folder for one machine only runs on that machine, whichever machine the shortcut names.
- **Output:** what the command prints is returned to the shortcut (up to 200,000 characters) and its end is shown in the dialog. Anything your shortcut does with it after that is up to the shortcut.

---

## The Mac app

Unibrow for the Mac browses the same machines over the same SMB and SSH code, so everything above about connections, host keys, several addresses, status checks and SMB3 encryption holds for it too. It has no terminal, quick actions, thumbnails, video player, AirPlay or Shortcuts yet, so the sections about those don't apply. What's different:

### The sandbox

The Mac app runs in the **App Sandbox** with the hardened runtime. Its entitlements (`Config/UnibrowMac.entitlements`) allow four things:

| Entitlement | What it's for |
|---|---|
| `app-sandbox` | Turns the sandbox on |
| `network.client` | Outgoing connections to your machines. It can't accept incoming ones |
| `files.user-selected.read-write` | Files and folders you pick in a panel or drag in from Finder, and where you drop a drag out |
| `files.downloads.read-write` | Your Downloads folder, where downloads go |

It can't read the rest of your home folder, and it has no access to the camera, microphone, contacts or location. If the app, or one of the libraries reading what a server sends, had a bug, this is the most it could reach.

A Release build, which is what `make mac-install` puts in `/Applications`, is signed with exactly those four. Xcode adds a fifth to builds signed for development (`get-task-allow`, which lets a debugger attach); Release builds leave it out, so with the hardened runtime, and System Integrity Protection on as it is by default, another program on your Mac can't attach to Unibrow as a debugger and read the passwords it's holding. Debug builds (`make mac`) keep it.

**One piece runs outside the sandbox: the Dock tile plug-in.** It keeps the icon you chose in Settings on the Dock while the app is closed (`unibrowDockTile/`). macOS has the Dock load a plug-in like this into a helper program of its own (`com.apple.dock.external.extra`), which isn't sandboxed, so it's written to do one thing:

- It draws one of the pictures built into it. It makes no network connections, and reads no files but those pictures and its own one-line settings file.
- It never sees a server, a password, or anything a server sent. The app doesn't share its settings or its container with it.
- The one thing it takes from outside is the name of an icon, in a notification from the app. A name that isn't one of its icons is ignored. Any program on your Mac could send that notification; the most it does is switch Unibrow's Dock icon to another of the four.

The first connection to a machine on your network makes macOS ask whether Unibrow may find devices on your local network. Without it, machines on your network can't be reached.

### Passwords

Passwords are kept in your **login keychain** as application passwords under `com.joeyscarim.unibrow`, with the same account names as on the iPhone (`machine|<id>|smb`, `machine|<id>|ssh`). You can see and delete them in Keychain Access.

- macOS lets Unibrow read them without asking, and asks you before letting any other app.
- They aren't synced through iCloud Keychain, and the two apps don't share them: backups never hold passwords, so a machine brought over from the iPhone asks for its password the first time.
- The password prompt has **Remember it in my Keychain**. With it off, the password is kept in memory until the app quits.
- A password is held in memory by each window and transfer that's using it.

### Uploads and replacing files

- **Nothing half-written under the real name.** A file is written under a hidden temporary name beside where it's going (`.name.unibrow-partial`), checked for size, and renamed into place. A file being replaced stays as it was until its replacement has fully arrived. Cancel and failure delete the temporary file. If the app is killed mid-upload, the temporary file is left on the server; trying the same upload again clears it.
- **A lost connection never costs both copies.** If the connection drops while the old file is being deleted, there's no telling whether the server did it. The new copy, which arrived whole, is kept under its temporary name and the error says where it is. Trying again finishes the job.
- **Replacing asks first.** A name that's already there offers Replace (Merge for a folder), Keep Both and Skip. Merging replaces files with the same names and leaves everything else in the folder alone.
- **A replaced file keeps its permissions** over SFTP: the new file is made with the old one's read, write and run permissions before any of it is written, so a private file is never readable by others on the server while its replacement arrives, and a script can still be run. It doesn't keep its owner: the new file belongs to the login you used. Set-user-ID bits are not carried over. On a share, the server decides who can open a new file from the folder it's in.
- **Links.** Replacing a link replaces the link, not what it points at. The temporary file is always made new, so a link someone left under that name on a shared server isn't written through. A share lists a link without saying what it leads to, so a copy looks first: a link to a folder is left out, and one the server won't open is reported, not copied as an empty file.
- **Names from the server.** Paths are built from names. A name with a slash in it, `.` or `..` is refused, so nothing a server sends can point a copy or a delete outside the folder it's working in.
- **Names going to a share.** A share puts `\` between folders, so a file your Mac calls `..\..\x` would be written two folders above where you sent it. A name with any of `\ / : * ? " < > |` in it is refused before anything is sent (on a Windows server a colon would make a hidden stream inside another file), and every path sent to a share is checked for a backslash. Uploads to SMB and SFTP servers send accented letters as single characters, as Finder does.

### Downloads

- **Never replace.** A download whose name is taken gets a number, like "notes 2.txt". Download To… and drags to Finder go only where you say.
- **Quarantined.** macOS marks what a sandboxed app downloads, so an app or script among your downloads is checked by Gatekeeper before it first runs, as if it came from a browser.
- **Whole or not at all.** Downloads use the same temporary name, and a drag to Finder is put together in the app's own temporary space and moved to where you dropped it only once it's complete.

### Deleting, renaming and moving

- **Deleting is for good**, since servers have no Trash. It always asks first, says so, and names what's selected.
- **Links are never followed.** A link is deleted as a link. Deleting a folder that holds a link to somewhere else leaves that somewhere else alone. (An SMB server that presents a link as an ordinary folder can't be told apart from one; there, as in Finder, the folder's contents go.) A share that does say something is a link would delete, rename or move the folder it leads to and leave the link, so Unibrow refuses all three for a link to a folder and says why.
- **It stops at the first thing it can't delete** and tells you, rather than carrying on around it.
- **Renaming and moving never replace.** If the new name is taken, it's refused.

### Copies on this Mac

Quick Look and other apps need a real file, so the app downloads a copy for them into a folder of its own, inside its sandbox container (`tmp/Unibrow-<UUID>/`, a new one each launch).

| Copy | How long it's kept |
|---|---|
| For Quick Look | Until the preview closes |
| For Open and Open With | Until you click Done for that file, or quit |
| For a drag to Finder | Until it's been moved to where you dropped it |

Anything left by a crash is deleted the next time the app starts, unless another copy of the app is running (they'd be its files).

**What Quick Look is given.** On the Mac, Quick Look is also how photos and videos are shown, so it's given every kind of file, up to 1 GB:

- **Web pages are shown as text.** HTML, XHTML and SVG files, saved pages (`.webarchive`, `.mhtml`) and link files (`.webloc`, `.url`) are shown as what's written in them, never opened as a page, so one from a server can't run scripts or load anything from the internet.
- **A file of no known type** is shown as text if its start reads as text.
- **Every other file** keeps its name and is shown the way Finder would show it. That includes documents, photos and videos, and any previewer that an app on your Mac adds for its own files.

**Open and Open With hand the file to another app**, which treats it like any file on your Mac, so open files only from machines you trust. While a file is open that way:

- A save is uploaded over the file on the server once it has settled, through the same replace steps as any upload.
- If the server's copy changed since you opened it, nothing is uploaded until you choose Replace Server Copy.
- Quitting asks first, because a save made after that wouldn't be uploaded.

### Transfers in the background

Each transfer opens connections of its own, so closing a window doesn't stop it. A transfer has no window to show a fingerprint in, so it **refuses an SSH server key that's new or has changed**; the key is trusted when a window first connects. Settings → Trusted Servers lists the trusted keys and can forget them.

Quitting while transfers run asks first, then stops them and waits a few seconds for each to delete its unfinished file.

### Other things it does

- **Open in Terminal** opens an `ssh://` link with your username and the machine's address in the Mac's Terminal. No password is passed, and Terminal checks the server's key against its own list (`~/.ssh/known_hosts`), not Unibrow's.
- **Import a Backup** reads the file you pick and adds its machines and favorites. Snippets and iPhone settings in it are ignored, and the file isn't kept.
- **Copy Path** puts the selected paths on the clipboard.
- **Debug builds only:** made-up demo machines and a self-check that works the windows (`-UnibrowDemo`, `-UnibrowCheck`). Neither is in a Release build.

### Where the Mac app keeps things

| Data | Location | Protection |
|------|----------|------------|
| Machines (no passwords), favorites, settings | UserDefaults, in the app's container | App Sandbox |
| SMB and SSH passwords | Login keychain (`com.joeyscarim.unibrow`) | Only Unibrow can read them without asking |
| SSH host keys (public) | UserDefaults, in the app's container | App Sandbox |
| Copies for Quick Look, other apps and drags | `tmp/Unibrow-<UUID>/` in the app's container | App Sandbox; deleted as above |
| Downloads | Your Downloads folder, or where you chose | Ordinary files, marked as downloaded |
| The name of the chosen Dock icon | `~/Library/Preferences/com.joeyscarim.unibrow.DockTile.plist`, kept by the Dock tile plug-in outside the container | None needed: one word, like `cyclops` |

---

## Other local data

| Data | Location | Protection |
|------|----------|------------|
| Machines (no passwords) | UserDefaults | Standard app sandbox |
| Snippets and favorites | UserDefaults | Standard app sandbox; plain text, so no secrets in snippets |
| Files app folders (bookmarks) | UserDefaults | Standard app sandbox; only work on this iPhone |
| SMB and SSH passwords | Keychain (`com.joeyscarim.unibrow`) | `WhenUnlocked` |
| Thumbnail cache key | Keychain (`com.joeyscarim.unibrow`) | `WhenUnlockedThisDeviceOnly` |
| Thumbnail blobs | Caches | AES-GCM + `.complete` |
| Video being played | Memory only | Not written to disk |
| Quick action output | Memory only | Not written to disk |
| File open in Quick Look | `tmp/Previews/` | `.complete`; deleted when the preview closes, and on launch |
| SSH host keys (public) | UserDefaults | Standard app sandbox |
| Display, player and terminal settings | UserDefaults | Non-sensitive |
| Backup file (Settings → General → Backup Settings) | Wherever you save it in Files | Plain JSON with machines, snippets, favorite folders, settings and the app icon. **No passwords** or trusted server keys, but snippets are readable |

---

## iOS sandbox

Like all App Store apps, unibrow runs in a **sandbox**. Other apps cannot read its Caches, tmp, or Keychain items on a non-jailbroken device. Thumbnail encryption adds **defense in depth** — cache files are ciphertext even if someone extracts the app container while the device is unlocked.

---

## Threat model

### What this app is good at

- Keeping SMB and SSH passwords in the Keychain, out of UserDefaults and backup files
- Encrypting thumbnail cache on disk with a per-install Keychain key
- SSH and SFTP encrypted always, with a warning when a machine's key changes, and optional SMB3 encryption
- No third-party servers or telemetry for file access
- Streaming videos and images without writing them to disk
- Deleting files opened in Quick Look as soon as they close, and never rendering web content from a server
- Running quick actions from Shortcuts only on an unlocked phone, only with saved commands, and only on machines whose key is already trusted
- On the Mac: staying inside the App Sandbox, never leaving half a file under a real name, never replacing a download, keeping a replaced file's permissions over SFTP, and never following a link when deleting

### What it does not protect against

- **Device unlocked + app in use** — decrypted thumbnails and the image or video being viewed are in memory, and there's no app-level passcode
- **Jailbroken or compromised devices** — sandbox and encryption assumptions weaken
- **Shoulder surfing** — no app-level PIN beyond the device passcode
- **Server-side access** — anyone who can sign in to a machine, or open its share, sees the same files
- **Secrets in snippets** — commands are plain text in the app's settings and in backup files
- **SMB encryption off** — LAN traffic may be readable on the network segment
- **Deleting the wrong thing** — a delete on a server can't be undone, on either app. The Mac app asks first, and that's the only safeguard
- **Files you open in other apps on the Mac** — once a file from a server is handed to another app, that app decides what happens with it
- **Other software on your Mac** — apps that aren't sandboxed can read your Downloads folder like any other folder

---

## Security-related source files

`Core/` is shared by both apps, `unibrow/` is the iPhone app, `unibrowMac/` is the Mac app and `unibrowDockTile/` is its Dock tile plug-in.

| File | Role |
|------|------|
| `Core/Security/KeychainIdentifiers.swift` | Shared Keychain service ID and legacy migration constants |
| `Core/Security/ThumbnailCacheEncryption.swift` | AES-GCM key generation and Keychain storage |
| `Core/Security/ProtectedFileStorage.swift` | File protection classes, encrypted thumbnail I/O |
| `Core/Security/KeychainService.swift` | SMB and SSH password Keychain access |
| `Core/SSH/SSHKnownHostsStore.swift` | Trusted SSH host keys |
| `Core/SSH/DirectTransferScripts.swift` | The scripts behind direct copying |
| `Core/SSH/QuickActionScript.swift` | The line a quick action types, and keeping it out of shell history |
| `Core/SSH/ShellChannel.swift` | The shell a quick action runs in, and closing it |
| `Core/SSH/MachineInfo.swift` | The Get Info script |
| `Core/RemoteFiles/FilePreview.swift` | Quick Look rules: which files, safe names, what's shown as text |
| `Core/RemoteFiles/RemoteFileSystem.swift` | `RemotePath`: building paths from names, and refusing unsafe ones |
| `Core/RemoteFiles/SMBRules.swift` | Which names a share can hold, and what an SMB error says about the connection |
| `Core/RemoteFiles/SMBFileSystem.swift` | Letting go of a share that stops answering; ignoring SIGPIPE |
| `Core/RemoteFiles/FileDates.swift` | Dates the protocols can't carry |
| `Core/Transfers/CopyEngine.swift` | Temporary names, replacing only once a copy is whole, cleaning up |
| `Core/Transfers/RemoteDelete.swift` | Deleting without following links |
| `Core/Transfers/PlaceConnector.swift` | Connections for transfers, which refuse unknown server keys |
| `Core/RemoteFiles/SFTPFileSystem.swift` | Making a new file with the permissions of the one it replaces |
| `Core/Machines/FilesAppFolders.swift` | Bookmarks to Files app folders |
| `Core/Machines/Machine.swift` | Per-machine `useEncryption` setting (`SMBService`) |
| `Core/Machines/MachinesStore.swift` | Password account names, deleting passwords, migration |
| `Core/Machines/PasswordStore.swift` | Reading and saving machine passwords |
| `Core/Backup/AppBackup.swift` | What backup files hold (no passwords) |
| `unibrow/SMB/SMBStore.swift` | SMB connection, encryption flag, cache handling |
| `unibrow/Features/Files/FilePreviewDownload.swift` | Quick Look downloads on the iPhone: protection and cleanup |
| `unibrow/Features/Settings/KnownHostsView.swift` | Known Hosts list: fingerprints, forgetting keys |
| `unibrow/Shortcuts/RunQuickActionIntent.swift` | Run Quick Action for Shortcuts and Siri |
| `unibrow/Features/Settings/SecurityView.swift` | The in-app Security page |
| `Config/UnibrowMac.entitlements` | What the Mac app's sandbox allows |
| `unibrowDockTile/DockTilePlugIn.swift` | The Dock tile plug-in, the one piece that runs outside the sandbox |
| `unibrowMac/Support/TemporaryFiles.swift` | The Mac app's temporary copies and their cleanup |
| `unibrowMac/Editing/EditSessions.swift` | Files open in other apps: uploading saves, checking the server's copy first |
| `unibrowMac/Browser/BrowserModel.swift` | Asking before replacing and deleting; numbering downloads |

---

## Reporting security issues

If you find a security vulnerability, please open a private disclosure (GitHub Security Advisory or direct contact to the maintainer) rather than a public issue, especially before a fix is available.
