<div align="center">
  <img src="docs/app-icon.png" alt="Unibrow app icon" width="128" style="border-radius: 22%;">
  <h1>Unibrow</h1>
  <p>A native iOS file browser and SSH terminal for your NAS, VPS and homelab. Browse SMB shares and SFTP folders, view photos and videos, copy files between machines, and open a shell — with security considered at each layer.</p>
</div>

## Features

Unibrow connects your iPhone directly to the machines on your network — no cloud, no middleman.

- 🖥️ One place to set up each machine, with SMB file sharing, SSH, or both
- 🗂️ Browse SMB shares, SFTP folders and Files app folders
- 🖼️ Photo and video thumbnails, full-screen gallery, built-in video players
- 📤 Copy files and folders between machines, directly when the source has SSH
- ⌨️ SSH terminal with snippets and quick actions
- 🔐 Passwords in Keychain, encrypted thumbnail cache, host key checks

### Machines

- **One machine, every service** — name, address, icon and Local/Remote tag, with SMB and SSH logins on the same machine
- **SMB shares** — add a machine's shares, each with an optional path on the machine's own disk (this is what lets the machine copy straight from a share)
- **Optional SMB3 encryption** per machine for encrypted traffic on the wire
- **Choose where it shows** — SSH can be used in Terminal, in Files (over SFTP), or both
- **Test before you save** and see live status dots for each service
- **Guides** — step-by-step setup for File Sharing and SSH on a Mac, Linux and Raspberry Pi, plus Wake on LAN, under Settings → About

### Browse files

- **SMB and SFTP** — each share, and the SSH home folder, appear as places on the machine
- **Files app folders** — add folders from the Files app (iCloud Drive, other apps) and browse them the same way
- **Favorites** — save folders and open them from Files; rename, reorder and remove them in Settings → Files → Favorites
- **List or grid**, sorted by name or date with folders first, with breadcrumbs you can tap
- **Hide hidden files** — optional filter for dotfiles and items the server marks hidden
- **Thumbnail cache** — see its size and clear it under Settings → Files → Browsing
- **Quick Look** — PDFs, text and code, Office and iWork documents, audio, and HEIC/TIFF/RAW photos; web pages and SVGs show as source, and the downloaded copy is deleted when you close it
- **Get Info, Copy Name and Copy Path** from the long-press menu

### Copy To

Long-press a file or folder and choose **Copy To…** to copy it to any machine with SSH, into a folder you pick over SFTP.

- **Direct transfers** — when the source machine has SSH too, it sends the file or folder straight to the destination itself, and the copy keeps going if you close the app
- **Through the phone** — otherwise the file is read here and written over SFTP, so keep the app open until it finishes
- **No half-written files** — copies land in a hidden partial file and are renamed into place only once complete
- **Replace or Keep Both** when the name is already taken, with progress and speed while it runs

What it doesn't do yet: copy *into* an SMB share or onto the phone, delete, rename or move files on a machine, copy several items at once, or resume a copy that stopped. See the roadmap.

### Photos & videos

- **Thumbnails** — JPEG, PNG, GIF and WebP photos, and video frames, shown at their natural aspect ratio
- **Full-screen gallery** — pinch to zoom, swipe between images, swipe down to dismiss, in the same order as the file list
- **Two video players** — Apple's player for MP4, MOV and M4V (with AirPlay), and VLC for MKV, AVI and everything else (with subtitles); swipe down to close either one
- **Autoplay Next Video and Repeat**

### Terminal

- **SSH sessions** sized to the screen, with a key bar for Esc, Tab, Ctrl, Alt and the arrow keys
- **Snippets** — saved commands in folders, inserted from the key bar or run as **quick actions** without opening a terminal
- **Shortcuts and Siri** — run a quick action with **Run Quick Action** and get its output back; only on an unlocked phone, and only on machines you've already trusted
- **Appearance** — font, size, cursor, bell, copy on select, scrollback, and a 16-color palette per theme
- **Known hosts** — asks before trusting a new server key and warns when one changes

### Settings & backup

- **Themes and app icons**, including the Cyclops icons (meet him as Browski under Settings → About)
- **Backup Settings** — export machines, snippets, favorites, settings and the icon to a JSON file, and restore it later (passwords are never included)
- **Docs in the app** — Roadmap, Security, Performance and Architecture under Settings → About

### Performance & storage

- **Smart thumbnails** — downsampled and cached on disk so folders load faster on repeat visits
- **Encrypted thumbnail cache** — cached previews are encrypted at rest on device
- **One SSH connection per machine**, shared by the terminal, SFTP and Copy To

### Privacy

- **Local-first** — files move only between your phone and your machines
- **No analytics or third-party file relay** — the app talks only to servers you configure
- **Passwords in Keychain** — credentials are not stored in plaintext preferences

See **[Privacy & Security](docs/SECURITY.md)** for the full threat model, data handling details, and how credentials and caches are protected.

See **[Performance](docs/PERFORMANCE.md)** for how thumbnails, video streaming, SSH connections and copying are kept fast.

See **[Architecture](docs/ARCHITECTURE.md)** for how the codebase is organized.

---

## Tech stack

| | |
|---|---|
| **Platform** | Native iOS (iPhone), iOS 26.5+ |
| **UI** | SwiftUI |
| **Language** | Swift 5 |
| **SMB** | [AMSMB2](https://github.com/amosavian/AMSMB2) 4.0.3 → [libsmb2](https://github.com/sahlberg/libsmb2) (dynamic framework) |
| **SSH & SFTP** | [Citadel](https://github.com/orlandos-nl/Citadel) on [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) |
| **Terminal** | [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) |
| **Media** | AVFoundation, AVKit, ImageIO, [VLCKit](https://code.videolan.org/videolan/VLCKit) |
| **Security** | Keychain Services, CryptoKit (AES-256-GCM), iOS Data Protection |
| **Storage** | UserDefaults (machines, snippets, favorites, settings), Keychain (passwords & cache key), encrypted on-disk thumbnail cache |
| **Dependencies** | Swift Package Manager — no third-party analytics or cloud SDKs |
| **Architecture** | Local-first; direct client ↔ server, no backend |

---

## Roadmap

The long-term goal: **one app for all your remote files and shells** — a unified file browser and remote terminal for your NAS, VPS, and homelab. The same list is in the app under Settings → About → Roadmap.

**Machines**
- [ ] **Several addresses per machine** — for example a home address and a Tailscale address, using whichever one is reachable
- [ ] **SSH keys** — sign in with a key instead of a password

**Files**
- [ ] **Transfer queue** — copy folders through the phone too, see every copy in one place, and resume ones that stopped
- [ ] **Search** — find files across your shares
- [ ] **Recents** — quick access to the folders you opened lately

**Video**
- [ ] **Switch VLC for MPV** — play the formats Apple's player can't using MPV instead of VLC
- [ ] **Audio track picker** — choose the language for videos with more than one audio track
- [ ] **Subtitle files** — load .srt files that sit next to a video

**Terminal**
- [ ] **Mosh** — shell sessions that survive flaky networks and switching between Wi-Fi and cellular
- [ ] **Post-quantum key exchange** — OpenSSH's ML-KEM key exchange when the machine supports it, falling back on its own when it doesn't

---

## License

Unibrow's own source code is licensed under the [MIT License](LICENSE).

This app uses [AMSMB2](https://github.com/amosavian/AMSMB2) (which wraps [libsmb2](https://github.com/sahlberg/libsmb2)) under the **GNU LGPL v2.1**. AMSMB2 is linked as a **dynamic framework** in the app bundle. If you distribute a build, you must comply with LGPL-2.1 for those components (including source availability for AMSMB2/libsmb2). See [LICENSE](LICENSE) for details.
