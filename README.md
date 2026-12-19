<div align="center">
  <img src="docs/app-icon.gif" alt="Unibrow's Cyclops app icon: a cyclops with a unibrow, glancing around and blinking" width="128">
  <h1>Unibrow</h1>
  <p>iOS remote file browser and terminal</p>
</div>

<p align="center">
  <img src="docs/screenshot-files.png" alt="The Files tab, listing machines with their SMB and SFTP status, Files app folders and favorites" width="250">
  <img src="docs/screenshot-terminal.png" alt="An SSH session on a Mac showing disk usage in color, with the key bar and a folder of snippets below" width="250">
  <img src="docs/screenshot-settings.png" alt="Settings, with sections for machines, files, the terminal and general settings" width="250">
</p>

## Setup

- **Machines**
  - **Connect once**: name, address and icon.
  - **Home and away**: several addresses per machine, like a home one and a Tailscale one, using whichever answers.
  - **Services**: SMB and SSH logins on the same machine.
  - **Status**: a live status dot for each service.

## Features

- **Files** · [See it in action](docs/screenshots/files.md)
  - **Browse**: SMB shares, SFTP folders and Files app folders.
  - **Favorites**: save folders and jump back to them.
  - **Gallery**: a grid of a folder's photos and videos, with its other files below. Photos open full screen, with pinch to zoom and swiping.
  - **File viewer**: videos, photos, PDFs, text, documents and audio.
  - **Copy To**: copy files to any machine with SSH, and folders when the machine they're on has SSH too.
- **Terminal** · [See it in action](docs/screenshots/terminal.md)
  - **SSH sessions**: sized to your screen, with a key bar.
  - **Snippets**: saved commands, organized in folders.
  - **Quick actions**: run a snippet without opening a terminal.
  - **Shortcuts and Siri**: run a quick action and get its output back.
  - **Appearance**: font, size, cursor and more.
- **Settings** · [See it in action](docs/screenshots/settings.md)
  - **Files**: browsing, the video player and favorites.
  - **Themes and app icons**: including the Cyclops.
  - **Backup**: export your setup to a file and restore it later.

## Privacy and security

- **Local only**: files move only between your phone and your machines, unless you turn on AirPlay.
- **No tracking**: no backend, no analytics and no third-party relay.
- **Passwords**: kept in the Keychain.
- **Encrypted cache**: thumbnails are encrypted on the phone.
- **Server keys**: asks before trusting a new one and warns when one changes.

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

## License

[MIT](LICENSE), except the Unibrow name, the Cyclops character and the app icons, which are not covered by it.

Unibrow uses [AMSMB2](https://github.com/amosavian/AMSMB2), [libsmb2](https://github.com/sahlberg/libsmb2) and [VLCKit](https://code.videolan.org/videolan/VLCKit) under the GNU LGPL v2.1, linked as dynamic frameworks. If you distribute a build, you must comply with the LGPL for those components, including making their source available. See [LICENSE](LICENSE) for details.
