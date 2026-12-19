# Privacy & Security

Unibrow is designed as a **local-first** file browser and terminal. Files on your machines go directly between them and your iPhone, over SMB or SSH. There is no cloud backend, analytics SDK, or third-party file relay. Folders you add from the Files app (iCloud Drive, other apps) are read through iOS instead; see [Files app folders](#files-app-folders).

The app has a plain-language version of this page at Settings → About → Guides → How Unibrow Works → Security (`unibrow/Features/Settings/SecurityView.swift`). Keep the two in step.

```
┌─────────────┐   SMB (optional SMB3 encryption)       ┌─────────────┐
│   unibrow   │ ◄────────────────────────────────────► │  Your NAS   │
│   (iOS)     │   SSH and SFTP (always encrypted)      │  / server   │
└─────────────┘                                        └─────────────┘
       │
       ▼
 Local only: Keychain · encrypted thumbnail cache
```

---

## Network security

### Direct SMB connection

- File listings, thumbnails, images, and videos are fetched over **SMB2/3** using [AMSMB2](https://github.com/amosavian/AMSMB2) (libsmb2).
- The app talks **only** to servers you configure. No other network endpoints are used for file access.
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

### What it does not protect against

- **Device unlocked + app in use** — decrypted thumbnails and the image or video being viewed are in memory, and there's no app-level passcode
- **Jailbroken or compromised devices** — sandbox and encryption assumptions weaken
- **Shoulder surfing** — no app-level PIN beyond the device passcode
- **Server-side access** — anyone who can sign in to a machine, or open its share, sees the same files
- **Secrets in snippets** — commands are plain text in the app's settings and in backup files
- **SMB encryption off** — LAN traffic may be readable on the network segment

---

## Security-related source files

| File | Role |
|------|------|
| `unibrow/Security/KeychainIdentifiers.swift` | Shared Keychain service ID and legacy migration constants |
| `unibrow/Security/ThumbnailCacheEncryption.swift` | AES-GCM key generation and Keychain storage |
| `unibrow/Security/ProtectedFileStorage.swift` | File protection classes, encrypted thumbnail I/O |
| `unibrow/Security/KeychainService.swift` | SMB and SSH password Keychain access |
| `unibrow/SMB/SMBStore.swift` | SMB connection, encryption flag, cache handling |
| `unibrow/SSH/SSHKnownHostsStore.swift` | Trusted SSH host keys |
| `unibrow/Features/Settings/KnownHostsView.swift` | Known Hosts list: fingerprints, forgetting keys |
| `unibrow/Features/Files/SendTo/DirectTransferScripts.swift` | The scripts behind direct copying |
| `unibrow/Features/Files/FilePreview.swift` | Quick Look downloads: which files, safe names, protection, cleanup |
| `unibrow/SSH/QuickActionScript.swift` | The line a quick action types, and keeping it out of shell history |
| `unibrow/SSH/ShellChannel.swift` | The shell a quick action runs in, and closing it |
| `unibrow/SSH/MachineInfo.swift` | The Get Info script |
| `unibrow/Machines/FilesAppFolders.swift` | Bookmarks to Files app folders |
| `unibrow/Shortcuts/RunQuickActionIntent.swift` | Run Quick Action for Shortcuts and Siri |
| `unibrow/Features/Settings/SecurityView.swift` | The in-app Security page |
| `unibrow/Machines/Machine.swift` | Per-machine `useEncryption` setting (`SMBService`) |
| `unibrow/Machines/MachinesStore.swift` | Password account names, deleting passwords, migration |
| `unibrow/Machines/PasswordStore.swift` | Reading and saving machine passwords |
| `unibrow/Shared/AppBackup.swift` | What backup files hold (no passwords) |

---

## Reporting security issues

If you find a security vulnerability, please open a private disclosure (GitHub Security Advisory or direct contact to the maintainer) rather than a public issue, especially before a fix is available.
