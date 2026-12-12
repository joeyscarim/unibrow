# Privacy & Security

Unibrow is designed as a **local-first** file browser. All file access goes directly between your iPhone and your SMB server. There is no cloud backend, analytics SDK, or third-party file relay.

```
┌─────────────┐     SMB (optional SMB3 encryption)     ┌─────────────┐
│   unibrow   │ ◄────────────────────────────────────► │  Your NAS   │
│   (iOS)     │                                        │  / server   │
└─────────────┘                                        └─────────────┘
       │
       ▼
 Local only: Keychain · encrypted thumbnail cache · temp video files
```

---

## Network security

### Direct SMB connection

- File listings, thumbnails, images, and videos are fetched over **SMB2/3** using [AMSMB2](https://github.com/amosavian/AMSMB2) (libsmb2).
- The app talks **only** to servers you configure. No other network endpoints are used for file access.

### Optional SMB3 encryption

Each saved connection has a **Use SMB3 Encryption** toggle.

When enabled, the app calls `connectShare(encrypted: true)`, which requests **SMB3 sealing** (payload encryption on the wire). If the server does not support it, the connection fails rather than silently falling back to unencrypted SMB3 data transfer.

When disabled, SMB traffic on your LAN is not encrypted at the SMB layer (credentials still use SMB authentication mechanisms).

**Recommendation:** Enable SMB3 encryption for connections over untrusted networks. On a trusted home LAN, leaving it off is a common tradeoff for compatibility.

### Direct transfers (Copy To)

When the machine a file is on has SSH, Copy To runs the copy **on that machine**: it signs in to the destination with `ssh` and sends the file there, without the file passing through the phone. The phone only starts it and checks progress, over the SSH logins you've already saved.

- **Keys.** If the source machine can't already sign in to the destination, Copy To offers to set it up. Only when you tap **Set Up and Copy Directly**, it creates a key on the source machine at `~/.ssh/unibrow_transfers_ed25519` (no passphrase, so it can run unattended) and adds its public half to `~/.ssh/authorized_keys` on the destination, with the comment `unibrow transfers from <machine>`. The private key never leaves the source machine and is never on the phone. To undo it, delete that line from `authorized_keys` (and the key files on the source).
- **What the key allows.** It's a normal SSH key for your user on the destination, not restricted to file copies, so anyone with access to your user on the source machine can also sign in to the destination. Only set it up between machines you trust equally.
- **Host keys.** The first time the source machine connects to a destination, it accepts and remembers the destination's host key (`StrictHostKeyChecking=accept-new`). After that, a changed key stops the transfer.
- **Leftovers.** A transfer's log and status live in `~/.cache/unibrow-transfers` on the source machine, removed when the phone sees it finish and cleared after 7 days otherwise. Half-sent files and folders are hidden (`.name.unibrow-partial`) and deleted if the copy doesn't finish.
- **Replacing a folder.** Choosing Replace when copying a folder deletes the existing folder at the destination, and everything in it, once the new copy has fully arrived.

---

## Credential storage

### Passwords → Keychain

Machine passwords (file sharing and SSH) are stored in the iOS **Keychain** under service ID **`com.joeyscarim.unibrow`**, not in plaintext in app preferences.

- Keyed by machine and service: `machine|<id>|smb` and `machine|<id>|ssh`
- Saved when you save a machine with a new or changed password
- Loaded when connecting

Machine details (name, address, shares, usernames, ports, encryption preference) are stored in **UserDefaults** without passwords.

Before the Machines tab, passwords were keyed by `host|share|username` (Files) and `ssh|<id>` (Terminal). Migration copies each one to the machine's own item and reads it back to check it; the old item stays as a fallback until the machine gets a new password, turns that service off or is deleted.

### What you should know

- Passwords use Keychain accessibility **`WhenUnlocked`** (available while the device is unlocked).
- Deleting a machine, or turning off its file sharing or SSH, removes the matching Keychain passwords.

---

## Thumbnail cache

Thumbnails are downsampled to **480px** max and cached on disk to avoid re-downloading from SMB.

Video thumbnails are made by reading only the byte ranges AVFoundation needs, in memory. No video data is written to disk for them.

### Encryption at rest

Disk cache files are **not plain JPEGs**. Each cached thumbnail is:

1. Downsampled to a small JPEG in memory
2. Encrypted with **AES-256-GCM** (CryptoKit)
3. Written as an opaque `.thumb` file under `Library/Caches/SMBThumbnailCache/`

### The encryption key

On **first use**, the app:

1. Generates a random 256-bit AES key (CryptoKit `SymmetricKey`)
2. Stores it in the Keychain under service **`com.joeyscarim.unibrow`** (account: `thumbnail-cache-encryption-key`)
3. Reuses that key until you **clear the thumbnail cache**, which deletes the key too

The key is:

- **Generated by the app** — not hardcoded, not derived from your SMB password
- **Per install** — `WhenUnlockedThisDeviceOnly`, not synced via iCloud Keychain
- **Automatic** — users never see or manage it
- **One key at a time** — clear cache removes cached files **and** the Keychain key; the next thumbnail generates a fresh key (not a pile of old keys)
- **Held in memory while the app runs** — after the first Keychain read, so loading a folder of cached thumbnails doesn't make one Keychain call per thumbnail. Clearing the cache drops the in-memory copy too

### Cache file identity

Each cached thumbnail is keyed by **saved connection ID**, file path, and file size. Two different servers with the same path will not share a cache entry.

### File protection

The thumbnail cache directory uses iOS **Data Protection** class **`.complete`**: files are inaccessible when the device is locked.

### In memory

While browsing, decrypted thumbnails (and the cache key) also live in memory for performance. This is expected for any image UI and is only present while the app is running.

---

## Temporary video files

Video playback requires a **local file** for `AVPlayer`. When you open a video:

1. The full file is downloaded from SMB to `tmp/SMBTempVideos/`
2. File protection **`.completeUnlessOpen`** is applied after download
3. The file is **deleted** when you close the player or leave the view
4. Leftover temp files from crashes are **swept on app launch**

This is the **most sensitive on-disk exposure** in the app: a full video exists locally until playback ends. Thumbnails and images do not persist full originals to disk in the same way.

---

## Full-size images

Opening an image in the gallery downloads the **entire file into memory** (`Data` → `UIImage`). No persistent temp file is written for images.

- **Disk:** No full-size copy left behind after you close the gallery
- **Memory:** Full resolution is held in RAM while viewing (and may remain briefly until released)

---

## Other local data

| Data | Location | Protection |
|------|----------|------------|
| Machines (no passwords) | UserDefaults | Standard app sandbox |
| SMB and SSH passwords | Keychain (`com.joeyscarim.unibrow`) | `WhenUnlocked` |
| Thumbnail cache key | Keychain (`com.joeyscarim.unibrow`) | `WhenUnlockedThisDeviceOnly` |
| Thumbnail blobs | Caches | AES-GCM + `.complete` |
| Temp videos (during playback) | tmp | `.completeUnlessOpen`, deleted on close |
| Hide hidden files preference | UserDefaults | Non-sensitive |
| Backup file (Settings → Backups) | Wherever you save it in Files | Plain JSON with machines and snippets. **No passwords** |

---

## iOS sandbox

Like all App Store apps, unibrow runs in a **sandbox**. Other apps cannot read its Caches, tmp, or Keychain items on a non-jailbroken device. Thumbnail encryption adds **defense in depth** — cache files are ciphertext even if someone extracts the app container while the device is unlocked.

---

## Threat model

### What this app is good at

- Keeping SMB passwords out of UserDefaults (for current saves)
- Encrypting thumbnail cache on disk with a per-install Keychain key
- Optional SMB3 encryption for network transport
- No third-party servers or telemetry for file access
- Cleaning up temp videos after playback

### What it does not protect against

- **Device unlocked + app in use** — decrypted thumbnails, full images in RAM, and temp videos are accessible to the running app
- **Jailbroken or compromised devices** — sandbox and encryption assumptions weaken
- **Shoulder surfing** — no app-level PIN beyond the device passcode
- **Server-side access** — anyone with access to the SMB share sees the same files
- **SMB encryption off** — LAN traffic may be readable on the network segment

---

## Security-related source files

| File | Role |
|------|------|
| `unibrow/Security/KeychainIdentifiers.swift` | Shared Keychain service ID and legacy migration constants |
| `unibrow/Security/ThumbnailCacheEncryption.swift` | AES-GCM key generation and Keychain storage |
| `unibrow/Security/ProtectedFileStorage.swift` | File protection classes, encrypted thumbnail I/O |
| `unibrow/Security/KeychainService.swift` | SMB password Keychain access |
| `unibrow/SMB/SMBStore.swift` | SMB connection, encryption flag, cache and temp file handling |
| `unibrow/SMB/SavedConnection.swift` | Per-connection `useEncryption` preference |

---

## Reporting security issues

If you find a security vulnerability, please open a private disclosure (GitHub Security Advisory or direct contact to the maintainer) rather than a public issue, especially before a fix is available.
