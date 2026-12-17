<div align="center">
  <img src="docs/app-icon-cyclops.png" alt="Unibrow's Cyclops app icon" width="128" style="border-radius: 22%;">
  <h1>Unibrow</h1>
  <p>iPhone file browser and SSH terminal for your NAS, VPS and homelab</p>
</div>

<p align="center">
  <img src="docs/screenshot-files.png" alt="The Files tab, listing machines with their SMB and SFTP status, Files app folders and favorites" width="250">
  <img src="docs/screenshot-terminal.png" alt="An SSH session on a Mac showing disk usage in color, with the key bar and a folder of snippets below" width="250">
  <img src="docs/screenshot-settings.png" alt="Settings, with sections for machines, files, the terminal and the theme" width="250">
</p>

## Features

- **Machines**
  - **One machine, every service**: name, address, icon and a Local or Remote tag, with SMB and SSH logins on the same machine.
  - **SMB shares**: each with an optional path on the machine's own disk, which lets the machine copy straight from a share. SMB3 encryption is optional per machine.
  - **Status and testing**: test a login before you save it, and see a live status dot for each service.
  - **Guides**: step-by-step setup for File Sharing and SSH on a Mac, Linux and Raspberry Pi, plus Wake on LAN, under Settings › About.
- **Files**
  - **Browse**: SMB shares, SFTP folders and Files app folders (iCloud Drive, other apps), in a list or grid, with breadcrumbs you can tap.
  - **Favorites**: save folders and open them from Files; rename, reorder and remove them in Settings › Files › Favorites.
  - **Quick Look**: PDFs, text and code, Office and iWork documents, audio, and HEIC, TIFF and RAW photos. The downloaded copy is deleted when you close it.
  - **Copy To**: copy a file or folder to any machine with SSH. When the source has SSH too, it sends the copy itself and keeps going if you close the app. Copies land in a hidden partial file and are renamed into place only once complete.
- **Photos and videos**
  - **Thumbnails**: JPEG, PNG, GIF and WebP photos and video frames, downsampled and cached encrypted on the phone.
  - **Gallery**: full screen, pinch to zoom, swipe between images, swipe down to close.
  - **Video players**: Apple's player for MP4, MOV and M4V (with AirPlay), and VLC for MKV, AVI and everything else (with subtitles). Autoplay next and repeat.
- **Terminal**
  - **SSH sessions**: sized to the screen, with a key bar for Esc, Tab, Ctrl, Alt and the arrow keys.
  - **Snippets**: saved commands in folders, typed from the key bar.
  - **Quick actions**: run a snippet without opening a terminal. Output keeps its colors, and **Open in Terminal** carries on in the same shell.
  - **Shortcuts and Siri**: run a quick action with **Run Quick Action** and get its output back. Only on an unlocked phone, and only on machines you've already trusted.
  - **Appearance**: font, size, cursor, bell, copy on select, scrollback, and a 16-color palette per theme.
- **Settings**
  - **Themes and app icons**, including the Cyclops icons. Meet him as Browski under Settings › About.
  - **Backup**: export machines, snippets, favorites, settings and the icon to a JSON file and restore it later. Passwords are never included.

## Privacy and security

Files move only between your phone and your machines. There's no backend, no analytics and no third-party relay. Passwords are kept in the Keychain, the thumbnail cache is encrypted, and the app asks before trusting a new server key and warns when one changes.

See [docs/SECURITY.md](docs/SECURITY.md) for the threat model and how credentials and caches are protected.

## Build from source

Requires Xcode 26 or later and an iPhone on iOS 26.5 or later.

```sh
git clone <this repo>
cd unibrow
cp Config/Signing.example.xcconfig Config/Signing.local.xcconfig   # then add your team ID
make debug
```

`make debug` builds, installs and launches the app on your connected iPhone, and `make release` does the same with a Release build. A free Personal Team works; its builds expire after 7 days. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how it's built and [docs/PERFORMANCE.md](docs/PERFORMANCE.md) for how it's kept fast.

## Roadmap

The same list is in the app under Settings › About › Roadmap.

- **Machines**: several addresses per machine (say, home and Tailscale), and signing in with SSH keys.
- **Files**: a transfer queue that resumes stopped copies, search across shares, and recent folders.
- **Video**: MPV in place of VLC, an audio track picker, and .srt subtitle files next to a video.
- **Terminal**: Mosh, and OpenSSH's post-quantum (ML-KEM) key exchange.

## License

[MIT](LICENSE)

Unibrow uses [AMSMB2](https://github.com/amosavian/AMSMB2) and [libsmb2](https://github.com/sahlberg/libsmb2) under the GNU LGPL v2.1, linked as a dynamic framework. If you distribute a build, you must comply with the LGPL for those components, including making their source available. See [LICENSE](LICENSE) for details.
