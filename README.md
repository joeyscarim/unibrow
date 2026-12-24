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
  - **Touchpad**: move, click and scroll the pointer of a Mac or a Linux computer from the phone, and type on it. Nothing to install on it.
  - **YouTube controls**: buttons for the YouTube keyboard shortcuts you need most, pressed on the computer.
  - **Shortcuts and Siri**: run a quick action and get its output back.
  - **Appearance**: font, size, cursor and more.
- **Settings** · [See it in action](docs/screenshots/settings.md)
  - **Files**: browsing, the video player and favorites.
  - **Themes and app icons**: including the Cyclops.
  - **Backup**: export your setup to a file and restore it later.

## On the Mac

A Mac app for the same machines, built on the same code: it moves files to and from them and opens terminals on them. It has no gallery or video player yet.

- **Browse**: SMB shares and SFTP folders, in as many windows and tabs as you like, with favorites in the sidebar.
- **Transfers**: upload and download files and folders, with progress, cancel and retry in a Transfers window.
- **Copy To**: copy files and folders from one machine to another, or to another folder on the same machine. They pass through the Mac on the way, or, where the machines have SSH, the one they're on sends them straight to the other and carries on if the Mac sleeps or Unibrow closes.
- **Finder**: drag files in from Finder and out to it.
- **Organize**: rename, move, delete and make folders.
- **Quick Look**: press Space to preview a file.
- **Open With**: open a file in another app, and saving there uploads it back.
- **Terminal**: an SSH session on any machine with SSH, in a tab of its own from its Terminal row in the sidebar, as many as you like, starting in the folder you're browsing. Or ⌘J for one in a pane under the files, which can be moved out to a tab. Find, themes, fonts and text size.
- **Snippets and quick actions**: the same saved commands as on the iPhone, in folders, from a menu. A quick action runs in a window that shows what it printed, and can carry on in a terminal.
- **Menu bar**: commands of your own in a menu at the top of the screen, as actions or as switches with a checkmark (like turning sleep off and on). They run on a machine over SSH, asking for the password when `sudo` wants one, or as scripts of yours on the Mac. Your quick actions can go there too, each on the machine you choose. Unibrow can show in the Dock, the menu bar or both, and open at login.
- **Your machines**: add them on the Mac, or import a backup from the iPhone, which brings its snippets too. Backups leave passwords out, so each is typed once.
- **App icon**: Forest, Ember, Violet or the Cyclops in the Dock, where it stays while the app is closed.

## Privacy and security

- **Local only**: files move only between your phone or Mac and your machines, unless you turn on AirPlay.
- **No tracking**: no backend, no analytics and no third-party relay.
- **Passwords**: kept in the Keychain.
- **Encrypted cache**: thumbnails are encrypted on the phone.
- **Server keys**: asks before trusting a new one and warns when one changes.
- **Sandboxed on the Mac**: the Mac app can reach your machines, your Downloads folder and the files you pick or drag in, and nothing else. Scripts you put in its scripts folder for the menu bar run outside the sandbox, as you; it can run them but not change them.

See [docs/SECURITY.md](docs/SECURITY.md) for the threat model and how credentials and caches are protected.

## Build from source

Requires Xcode 27 or later and an iPhone on iOS 26.5 or later.

```sh
git clone <this repo>
cd unibrow
cp Config/Signing.example.xcconfig Config/Signing.local.xcconfig   # then add your team ID
make debug
```

`make debug` builds, installs and launches the app on your connected iPhone, and `make release` does the same with a Release build. A free Personal Team works; its builds expire after 7 days.

The Mac app needs macOS 26 or later and uses the same signing setup:

```sh
make mac            # build the Mac app and open it
make mac-install    # Release build, copied to /Applications
make test           # tests for the code both apps share
```

`make help` lists the rest, including `make test-servers`, which also tests against an SSH server started on your Mac for the run, and `make mac-check`, where a Debug build works its own windows against made-up machines. `make mac-check-servers` also tries its terminal against a shell on an SSH server started the same way.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how it's built and [docs/PERFORMANCE.md](docs/PERFORMANCE.md) for how it's kept fast.

## License

[MIT](LICENSE), except the Unibrow name, the Cyclops character and the app icons, which are not covered by it.

Unibrow uses [AMSMB2](https://github.com/amosavian/AMSMB2), [libsmb2](https://github.com/sahlberg/libsmb2) and [VLCKit](https://code.videolan.org/videolan/VLCKit) under the GNU LGPL v2.1, linked as dynamic frameworks. The Mac app uses the first two and not VLCKit. If you distribute a build, you must comply with the LGPL for those components, including making their source available. See [LICENSE](LICENSE) for details.
