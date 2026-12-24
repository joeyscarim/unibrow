import SwiftUI

/// Settings → About → Guides: how to set up the machines Unibrow connects to, and
/// what to do when something doesn't work. Each guide is one page, listed
/// under the kind of machine it's for.
enum Guide: String, CaseIterable, Identifiable {
    case macFileSharing
    case macSSH
    case macTouchpad
    case macWakeOnLAN
    case linuxSSH
    case linuxTouchpad
    case smbOrSFTP
    case zshColors
    case awayFromHome
    case troubleshooting
    case shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .macFileSharing: "File Sharing"
        case .macSSH: "Remote Login (SSH)"
        case .macTouchpad: "Touchpad"
        case .macWakeOnLAN: "Wake on LAN"
        case .linuxSSH: "Turn On SSH"
        case .linuxTouchpad: "Touchpad"
        case .smbOrSFTP: "SMB or SFTP?"
        case .zshColors: "Colors in zsh"
        case .awayFromHome: "Away From Home"
        case .troubleshooting: "Can't Connect?"
        case .shortcuts: "Shortcuts and Siri"
        }
    }

    var systemImage: String {
        switch self {
        case .macFileSharing: "externaldrive.connected.to.line.below"
        case .macSSH, .linuxSSH: "apple.terminal"
        case .macTouchpad, .linuxTouchpad: "computermouse"
        case .macWakeOnLAN: "power"
        case .smbOrSFTP: "arrow.triangle.branch"
        case .zshColors: "paintpalette"
        case .awayFromHome: "globe"
        case .troubleshooting: "wrench.and.screwdriver"
        case .shortcuts: "square.2.layers.3d"
        }
    }

    var device: Device {
        switch self {
        case .macFileSharing, .macSSH, .macTouchpad, .macWakeOnLAN: .mac
        case .linuxSSH, .linuxTouchpad: .linux
        case .smbOrSFTP, .zshColors, .awayFromHome, .troubleshooting: .anyMachine
        case .shortcuts: .iPhone
        }
    }

    @ViewBuilder
    var page: some View {
        switch self {
        case .macFileSharing: MacFileSharingGuide()
        case .macSSH: MacSSHGuide()
        case .macTouchpad: MacTouchpadGuide()
        case .macWakeOnLAN: MacWakeOnLANGuide()
        case .linuxSSH: LinuxSSHGuide()
        case .linuxTouchpad: LinuxTouchpadGuide()
        case .smbOrSFTP: SMBOrSFTPGuide()
        case .zshColors: ZshColorsGuide()
        case .awayFromHome: AwayFromHomeGuide()
        case .troubleshooting: TroubleshootingGuide()
        case .shortcuts: ShortcutsGuide()
        }
    }

    /// The kind of machine a guide is for, a section each on the Guides page.
    enum Device: CaseIterable, Identifiable {
        case mac
        case linux
        case anyMachine
        case iPhone

        var id: Self { self }

        var title: String {
            switch self {
            case .mac: "Mac"
            case .linux: "Linux"
            case .anyMachine: "Any Machine"
            case .iPhone: "iPhone"
            }
        }

        var guides: [Guide] {
            Guide.allCases.filter { $0.device == self }
        }
    }
}

/// Settings → About → Guides: every guide, grouped by the kind of machine it's
/// for, then the pages on how the app itself works.
struct GuidesView: View {
    var body: some View {
        List {
            ForEach(Guide.Device.allCases) { device in
                Section(device.title) {
                    ForEach(device.guides) { guide in
                        GuideLink(guide)
                    }
                }
            }

            Section("How Unibrow Works") {
                NavigationLink {
                    SecurityView()
                } label: {
                    Label("Security", systemImage: "lock.shield")
                }

                NavigationLink {
                    PerformanceView()
                } label: {
                    Label("Performance", systemImage: "gauge.with.dots.needle.67percent")
                }

                NavigationLink {
                    ArchitectureView()
                } label: {
                    Label("Architecture", systemImage: "square.stack.3d.up")
                }

                NavigationLink {
                    RoadmapView()
                } label: {
                    Label("Roadmap", systemImage: "map")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Guides")
    }
}

// MARK: - Guides

private struct SMBOrSFTPGuide: View {
    var body: some View {
        GuidePage(.smbOrSFTP) {
            Section {
                Text("Files can reach a machine two ways. Both can browse, show thumbnails and play videos, and a machine can use both at once. Copy To sends files from either, but only to machines with SSH.")
            }

            Section("File Sharing (SMB)") {
                DocRow(
                    title: "What It Is",
                    detail: "The file sharing built into Macs, Windows and most NASes. You choose which folders to share, and each one becomes a folder in Files.",
                    systemImage: "externaldrive.connected.to.line.below"
                )
                DocRow(
                    title: "Good For",
                    detail: "Big files like videos, at home. It's usually the quickest way to read files over Wi-Fi.",
                    systemImage: "bolt"
                )
                DocRow(
                    title: "Keep in Mind",
                    detail: "Only shared folders can be reached. Encryption is up to the machine: turn on SMB3 Encryption when it supports it. Never open file sharing to the internet.",
                    systemImage: "exclamationmark.triangle"
                )
            }

            Section("SFTP") {
                DocRow(
                    title: "What It Is",
                    detail: "File access that comes with SSH. Once SSH is on, there's nothing else to set up.",
                    systemImage: "lock"
                )
                DocRow(
                    title: "Good For",
                    detail: "Linux servers, Raspberry Pis, and machines you reach from away from home. It's always encrypted and uses the same login as the terminal.",
                    systemImage: "server.rack"
                )
                DocRow(
                    title: "Keep in Mind",
                    detail: "You can see everything your user can, starting from your home folder. Each read waits for an answer, so it can be slower than SMB on the same network.",
                    systemImage: "exclamationmark.triangle"
                )
            }

            Section("Which to Use") {
                DocRow(
                    title: "A Mac, PC or NAS at Home",
                    detail: "File sharing for the folders you browse. Turn on SSH too, so Copy To can send files straight from it to another machine.",
                    systemImage: "desktopcomputer"
                )
                DocRow(
                    title: "A Linux Server",
                    detail: "SFTP. SSH is probably on already.",
                    systemImage: "server.rack"
                )
                DocRow(
                    title: "Away From Home",
                    detail: "SFTP, or either one over a private network like Tailscale.",
                    systemImage: "globe"
                )
            }
        }
    }
}

private struct MacFileSharingGuide: View {
    var body: some View {
        GuidePage(.macFileSharing) {
            Section {
                GuideStep(1, "Open **System Settings → General → Sharing** and turn on **File Sharing**.")
                GuideStep(2, "Click ⓘ next to File Sharing. Under **Shared Folders**, click **+** and choose the folders to share, like Movies or an external drive.")
                GuideStep(3, "Click **Options…** and check that **Share files and folders using SMB** is on. Then tick your account under **Windows File Sharing** and enter your password. Without this, Unibrow can't sign in.")
                GuideStep(4, "Note the **Local hostname** at the bottom of the Sharing page, like *Your-Mac.local*.")
            } header: {
                Text("On the Mac")
            }

            Section {
                GuideStep(1, "In **Settings → Machines**, add a machine with the Mac's hostname as its address.")
                GuideStep(2, "Tap **File Sharing (SMB)** and turn it on. The username is your Mac account's short name, and the password is the one you log in to the Mac with.")
                GuideStep(3, "Under **Shares**, add each folder by the name it has in Shared Folders, like “Movies”.")
                GuideStep(4, "Turn on **SMB3 Encryption**, then tap **Test Connection**.")
            } header: {
                Text("In Unibrow")
            } footer: {
                Text("Not sure of the short name? Run this in the Mac's Terminal:")
            }

            Section {
                GuideCommand("whoami")
            }

            Section {
                Text("A sleeping Mac can't share its files.")
                Text("On a desktop Mac, open **System Settings → Energy** and turn on **Prevent automatic sleeping when the display is off** and **Wake for network access**.")
                Text("On a laptop, open **System Settings → Battery → Options**, turn on **Prevent automatic sleeping on power adapter when the display is off**, and keep it plugged in.")
            } header: {
                Text("Keep It Awake")
            } footer: {
                Text("Or let it sleep and wake it when you need it: see Wake on LAN.")
            }

            Section {
                Text("Turn on Remote Login (SSH) on the Mac too, and Copy To can send files straight from it to your other machines.")
            }
        }
    }
}

private struct MacSSHGuide: View {
    var body: some View {
        GuidePage(.macSSH) {
            Section {
                Text("SSH is for the terminal, browsing files over SFTP, and Copy To. On a Mac it's called Remote Login.")
            }

            Section {
                GuideStep(1, "Open **System Settings → General → Sharing** and turn on **Remote Login**.")
                GuideStep(2, "Click ⓘ next to Remote Login and choose who can log in.")
                GuideStep(3, "Turn on **Allow full disk access for remote users**. Without it, Desktop, Documents, Downloads and external drives look empty over SFTP.")
            } header: {
                Text("On the Mac")
            }

            SSHInUnibrowSection()
        }
    }
}

private struct MacTouchpadGuide: View {
    var body: some View {
        GuidePage(.macTouchpad) {
            Section {
                Text("Use your iPhone as the Mac's mouse and keyboard: move and click the pointer, scroll, type, and work YouTube like a TV remote. It goes over the terminal's SSH connection, so there's nothing to install on the Mac.")
            }

            Section {
                GuideStep(1, "Turn on **Remote Login**. See Remote Login (SSH).")
                GuideStep(2, "Open **System Settings → Privacy & Security → Accessibility** and click **+**.")
                GuideStep(3, "Press **⌘⇧G**, type **/usr/libexec/sshd-keygen-wrapper**, press Return, then click **Open**.")
                GuideStep(4, "Make sure **sshd-keygen-wrapper** is switched on in the list.")
            } header: {
                Text("On the Mac")
            } footer: {
                Text("Everything that comes in over SSH runs through sshd-keygen-wrapper, so that's what macOS asks about, not Unibrow. Until it's allowed, the touchpad says so and nothing happens on the Mac. To jump straight to the Accessibility list, run this in the Mac's Terminal:")
            }

            Section {
                GuideCommand(#"open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility""#)
            }

            Section {
                GuideStep(1, "Open the Mac in **Terminal**.")
                GuideStep(2, "Tap the mouse button: on the key bar above the keyboard, or under the terminal when the keyboard is hidden.")
            } header: {
                Text("In Unibrow")
            } footer: {
                Text("While the touchpad is open, the Mac's pointer is drawn bigger so it's easy to follow from across the room. It goes back to its size when you close the touchpad.")
            }

            Section {
                DocRow(
                    title: "Move",
                    detail: "Slide a finger. Faster slides go further, like a trackpad.",
                    systemImage: "hand.point.up.left"
                )
                DocRow(
                    title: "Click",
                    detail: "Tap to click and double-tap to double-click. Tap with two fingers to right-click. The L and R buttons click too.",
                    systemImage: "cursorarrow.click"
                )
                DocRow(
                    title: "Drag",
                    detail: "Touch and hold, then slide.",
                    systemImage: "hand.draw"
                )
                DocRow(
                    title: "Scroll",
                    detail: "Slide your thumb along the strip on the right. Flick it to keep going.",
                    systemImage: "arrow.up.and.down"
                )
            } header: {
                Text("The Touchpad")
            }

            Section {
                Text("Tap the keyboard button at the bottom right of the touchpad. What you type goes to the Mac, and the key bar's esc, tab and arrows press the Mac's keys.")
                Text("**ctrl**, **alt** and **cmd** hold ⌃, ⌥ and ⌘ for the next key, so **cmd** then **c** copies.")
                Text("Tap the mouse button to go back to the touchpad, or the terminal button to type in the shell again.")
            } header: {
                Text("Type on the Mac")
            }

            Section {
                Text("Tap the play button at the bottom right of the touchpad to swap the pad for a remote. It presses YouTube's keyboard shortcuts, so have a YouTube video open in the browser, in front.")
                Text("The round pad plays and pauses in the middle, skips 10 seconds with ◀ ▶, and changes the volume with ▲ ▼. Beside it are full screen, search, jumping through the video, and the browser's back and zoom. Mute is at the bottom left.")
            } header: {
                Text("YouTube Remote")
            } footer: {
                Text("The touchpad remembers which one you used last.")
            }
        }
    }
}

private struct LinuxSSHGuide: View {
    var body: some View {
        GuidePage(.linuxSSH) {
            Section {
                Text("SSH is for the terminal, browsing files over SFTP, and Copy To.")
            }

            Section {
                Text("Debian, Ubuntu and Raspberry Pi OS:")
                GuideCommand("sudo apt install openssh-server")
                GuideCommand("sudo systemctl enable --now ssh")
                Text("Fedora:")
                GuideCommand("sudo dnf install openssh-server")
                GuideCommand("sudo systemctl enable --now sshd")
                Text("Bazzite and other Fedora Atomic systems have it installed, so just turn it on:")
                GuideCommand("sudo systemctl enable --now sshd")
            } header: {
                Text("On the Machine")
            } footer: {
                Text("Most servers have SSH on already. For a Raspberry Pi, you can turn it on while setting up the card in Raspberry Pi Imager.")
            }

            SSHInUnibrowSection()
        }
    }
}

private struct LinuxTouchpadGuide: View {
    var body: some View {
        GuidePage(.linuxTouchpad) {
            Section {
                Text("Use your iPhone as the computer's mouse and keyboard, and work YouTube like a TV remote, as on a Mac (see the Mac's Touchpad guide for how). It works on any desktop, Wayland or X11, and in Steam's Game Mode.")
            }

            Section {
                GuideStep(1, "Turn on SSH. See Turn On SSH.")
                GuideStep(2, "Log in at the computer itself, as the user Unibrow signs in with over SSH.")
            } header: {
                Text("On the Computer")
            } footer: {
                Text("The touchpad adds a virtual mouse and keyboard while it's open, which needs Python 3 and Steam's device rules. Bazzite and SteamOS have both. Elsewhere, install Steam or its steam-devices package; the touchpad says if something's missing.")
            }

            Section {
                Text("Typing goes by the keys of a US keyboard, so the computer's keyboard layout should be US too. Characters a US keyboard can't type, like é and emoji, are left out.")
                Text("**cmd** on the key bar is the Super key. Hold **ctrl** for shortcuts like copy and paste.")
                Text("The pointer isn't drawn bigger, as it is on a Mac, and it speeds up with faster slides as the computer's own mouse does.")
            } header: {
                Text("Differences From a Mac")
            }
        }
    }
}

/// Adding SSH to a machine in Unibrow, the same for a Mac or Linux.
private struct SSHInUnibrowSection: View {
    var body: some View {
        Section {
            GuideStep(1, "In **Settings → Machines**, open the machine and turn on **SSH**.")
            GuideStep(2, "Enter the username and password you log in to the machine with. Leave the port at 22 unless you've changed it.")
            GuideStep(3, "Tap **Test Connection**. The first time, you're shown the machine's key to trust.")
        } header: {
            Text("In Unibrow")
        }
    }
}

private struct MacWakeOnLANGuide: View {
    var body: some View {
        GuidePage(.macWakeOnLAN) {
            Section {
                Text("A sleeping Mac can't share files or answer SSH. Instead of keeping it awake all the time, let it sleep and wake it over the network when you need it.")
            }

            Section {
                GuideStep(1, "On a desktop Mac, open **System Settings → Energy** and turn on **Wake for network access**.")
                GuideStep(2, "On a laptop, open **System Settings → Battery → Options** and set **Wake for network access** to **Always** or **Only on Power Adapter**. Keep it plugged in.")
                GuideStep(3, "Connect it with Ethernet if you can. Waking over Wi-Fi is hit or miss.")
            } header: {
                Text("On the Mac")
            } footer: {
                Text("To check it's on, run this in the Mac's Terminal. womp 1 means it is.")
            }

            Section {
                GuideCommand("pmset -g | grep womp")
            }

            Section {
                Text("With an Apple TV or HomePod at home, you may not need anything else. It answers for the sleeping Mac and wakes it when something connects to it.")
                Text("Open the Mac in Unibrow and give it a few seconds. If the first try times out, try again once it's awake.")
            } header: {
                Text("Wake It by Connecting")
            }

            Section {
                Text("Another machine at home that's always on, like a Linux server or Raspberry Pi, can wake the Mac with a magic packet. Unibrow doesn't send one itself.")
                Text("On the Mac, find its Ethernet address. Use the one under the port it's plugged in with:")
                GuideCommand("networksetup -listallhardwareports")
                Text("On the always-on machine, with Debian, Ubuntu or Raspberry Pi OS:")
                GuideCommand("sudo apt install wakeonlan")
                GuideCommand("wakeonlan aa:bb:cc:dd:ee:ff")
                Text("Or on another Mac with Homebrew:")
                GuideCommand("brew install wakeonlan")
            } header: {
                Text("Wake It With a Magic Packet")
            } footer: {
                Text("Save the wakeonlan command as a snippet for the always-on machine, and waking the Mac is one tap in Terminal.")
            }

            Section {
                DocRow(
                    title: "Sleep, Not Shut Down",
                    detail: "A Mac only wakes from sleep. Once it's shut down, it has to be turned on by hand. On a desktop Mac, turn on Start up automatically after a power failure in Energy so a power cut doesn't leave it off.",
                    systemImage: "moon"
                )
                DocRow(
                    title: "Away From Home",
                    detail: "Magic packets only travel on your home network, so they can't be sent over Tailscale. Connect to the always-on machine over Tailscale and send it from there.",
                    systemImage: "globe"
                )
            } header: {
                Text("Good to Know")
            }
        }
    }
}

private struct ZshColorsGuide: View {
    var body: some View {
        GuidePage(.zshColors) {
            Section {
                Text("Unibrow's terminal shows full color, but many shells don't use it until asked. Each step below adds lines to **~/.zshrc** on the machine.")
                Text("Open it in the terminal with nano, paste the lines at the end, then save with **ctrl O** and leave with **ctrl X**:")
                GuideCommand("nano ~/.zshrc")
                Text("Then reload it, or reconnect:")
                GuideCommand("source ~/.zshrc")
            } footer: {
                Text("The colors themselves come from the machine's theme, under its SSH settings in Settings → Machines.")
            }

            Section {
                Text("On a Mac:")
                GuideCommand("export CLICOLOR=1")
                Text("On Linux:")
                GuideCommand("alias ls='ls --color=auto'")
            } header: {
                Text("Colored ls")
            } footer: {
                Text("Folders, links and programs each get their own color.")
            }

            Section {
                GuideCommand("PROMPT='%F{green}%n@%m%f %F{blue}%~%f %# '")
            } header: {
                Text("Colored Prompt")
            } footer: {
                Text("Shows you@machine in green and the folder you're in in blue. Give each machine its own color to tell them apart at a glance: red, yellow, magenta and cyan work too.")
            }

            Section {
                GuideCommand("alias grep='grep --color=auto'")
            } header: {
                Text("Colored grep")
            } footer: {
                Text("Highlights what matched in each line.")
            }

            Section {
                Text("Syntax highlighting colors a command as you type it, red until it's one that exists. Autosuggestions offer the rest of a command from your history in gray: tap ▶ on the key bar to take it.")
                Text("On a Mac with Homebrew, install them:")
                GuideCommand("brew install zsh-autosuggestions zsh-syntax-highlighting")
                Text("and add to ~/.zshrc:")
                GuideCommand("""
                source $(brew --prefix)/share/zsh-autosuggestions/zsh-autosuggestions.zsh
                source $(brew --prefix)/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
                """)
                Text("On Debian, Ubuntu or Raspberry Pi OS, install them:")
                GuideCommand("sudo apt install zsh-autosuggestions zsh-syntax-highlighting")
                Text("and add to ~/.zshrc:")
                GuideCommand("""
                source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
                source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
                """)
            } header: {
                Text("Highlighting and Suggestions")
            } footer: {
                Text("Keep the syntax highlighting line last in ~/.zshrc.")
            }

            Section {
                Text("Macs use zsh already. Most Linux machines start in bash; to switch:")
                GuideCommand("sudo apt install zsh")
                GuideCommand("chsh -s $(which zsh)")
                Text("Then reconnect. The first time, zsh offers to make a ~/.zshrc for you.")
            } header: {
                Text("Not Using zsh Yet?")
            }
        }
    }
}

private struct AwayFromHomeGuide: View {
    var body: some View {
        GuidePage(.awayFromHome) {
            Section {
                Text("Addresses like *Your-Mac.local* or *192.168.1.20* only work on your own Wi-Fi. To reach your machines from anywhere, put them and this iPhone on a private network like Tailscale. Nothing needs opening on your router.")
            }

            Section {
                GuideStep(1, "Install Tailscale on the machine and on this iPhone, and sign in to the same account on both.")
                GuideStep(2, "In the Tailscale app, find the machine's name, like *your-mac*, or its address starting with 100.")
                GuideStep(3, "In **Settings → Machines**, open the machine and tap **Add Address**. Enter the Tailscale name or address under its home one.")
            } header: {
                Text("With Tailscale")
            } footer: {
                Text("Unibrow tries every address at once and uses the first in the list that answers: the home one on your Wi-Fi, Tailscale everywhere else. Tailscale runs as a VPN on the iPhone, so it needs to be connected in the Tailscale app. Your own VPN, like WireGuard on your router, works the same way.")
            }

            Section {
                DocRow(
                    title: "Local or Remote",
                    detail: "The tag on each machine is worked out from the address it answers at. If it's wrong, change it under Network in the machine's settings.",
                    systemImage: "tag"
                )
                DocRow(
                    title: "One Address Is Fine Too",
                    detail: "Tailscale addresses work at home as well, so a machine can have just its Tailscale address. A home address first is often faster on your own Wi-Fi.",
                    systemImage: "point.3.connected.trianglepath.dotted"
                )
                DocRow(
                    title: "Host Keys",
                    detail: "When a new address shows the same SSH host key you already trusted at another of the machine's addresses, it's the same machine, so you aren't asked again.",
                    systemImage: "key"
                )
                DocRow(
                    title: "Don't Open File Sharing",
                    detail: "Never forward SMB's port 445 on your router: file sharing isn't safe on the open internet. A private network keeps it off the internet entirely.",
                    systemImage: "exclamationmark.triangle"
                )
            } header: {
                Text("Good to Know")
            }
        }
    }
}

private struct TroubleshootingGuide: View {
    var body: some View {
        GuidePage(.troubleshooting) {
            Section {
                DocRow(
                    title: "Local Network Access",
                    detail: "Unibrow needs it to reach machines at home. Turn on Unibrow in the iPhone's Settings → Privacy & Security → Local Network.",
                    systemImage: "wifi"
                )
                DocRow(
                    title: "A Red Dot",
                    detail: "The machine didn't answer on that service's port, at any of its addresses. It may be asleep, turned off, or on a network this iPhone isn't on.",
                    systemImage: "exclamationmark.circle"
                )
                DocRow(
                    title: "Away From Home",
                    detail: "Home addresses like .local names and 192.168.x.x only work on the same Wi-Fi. See Away From Home.",
                    systemImage: "globe"
                )
                DocRow(
                    title: "A Firewall",
                    detail: "Macs let sharing through on their own. On Linux with ufw, allow the services you use:",
                    systemImage: "flame"
                )
                GuideCommand("sudo ufw allow ssh")
                GuideCommand("sudo ufw allow samba")
            } header: {
                Text("Can't Reach the Machine")
            }

            Section {
                DocRow(
                    title: "Sign-In Fails on a Mac",
                    detail: "Tick your account under Windows File Sharing in the File Sharing options, and use your account's short name.",
                    systemImage: "person.crop.circle.badge.xmark"
                )
                DocRow(
                    title: "Fails Only With Encryption",
                    detail: "The machine can't do SMB3 Encryption. Turn it off for that machine, knowing others on the network could see what's sent.",
                    systemImage: "lock.slash"
                )
                DocRow(
                    title: "Share Not Found",
                    detail: "Share Name has to be the name the machine shares the folder under, not its path on disk.",
                    systemImage: "questionmark.folder"
                )
            } header: {
                Text("File Sharing")
            }

            Section {
                DocRow(
                    title: "Empty Folders on a Mac",
                    detail: "Turn on Allow full disk access for remote users under Remote Login in the Mac's Sharing settings.",
                    systemImage: "folder"
                )
                DocRow(
                    title: "The Machine's Key Changed",
                    detail: "Expected after reinstalling the machine's system. Otherwise, don't connect. If you expected it, compare the fingerprint and tap Trust New Key.",
                    systemImage: "key"
                )
            } header: {
                Text("SSH")
            }
        }
    }
}

private struct ShortcutsGuide: View {
    var body: some View {
        GuidePage(.shortcuts) {
            Section {
                Text("Run your quick actions from Siri, the Shortcuts app, the Action button, the Home Screen or Control Center, without opening Unibrow. What the command prints comes back, so a shortcut can show it, copy it or send it on.")
            }

            Section {
                GuideStep(1, "Go to **Settings → Terminal → Snippets** and add a snippet, or tap one to edit it.")
                GuideStep(2, "Leave **Run Immediately** on, and turn on **Quick Action**.")
                GuideStep(3, "To always run it on one machine, put it in a folder for that machine. Otherwise you'll pick the machine in the shortcut, or be asked.")
                GuideStep(4, "Open the machine in **Terminal** once and trust its key, if you haven't already.")
            } header: {
                Text("First, Make a Quick Action")
            } footer: {
                Text("Snippets that only type a command, with Run Immediately off, need a terminal, so they don't show up in Shortcuts.")
            }

            Section {
                Text("Say **“Run *name* in Unibrow”**, using the quick action's name. Or say **“Run a quick action in Unibrow”** and Siri asks which one.")
                Text("Siri reads out the end of what the command printed, or that it's done.")
            } header: {
                Text("Ask Siri")
            } footer: {
                Text("Short, easy-to-say names work best, like “Disk Space” or “Restart Plex”.")
            }

            Section {
                GuideStep(1, "Open the **Shortcuts** app and tap **+**.")
                GuideStep(2, "Search for **Unibrow** and choose **Run Quick Action**.")
                GuideStep(3, "Tap **Quick Action** to pick one. Tap **Machine** to choose where it runs, or leave it empty.")
                GuideStep(4, "Add actions after it to use the output, like **Show Result**, **Copy to Clipboard** or **Send Message**.")
            } header: {
                Text("Build a Shortcut")
            }

            Section {
                DocRow(
                    title: "Action Button",
                    detail: "In the iPhone's Settings, go to Action Button, choose Shortcut, and pick yours.",
                    systemImage: "button.vertical.right.press"
                )
                DocRow(
                    title: "Home Screen",
                    detail: "In the Shortcuts app, long-press the shortcut, tap Share, then Add to Home Screen.",
                    systemImage: "apps.iphone"
                )
                DocRow(
                    title: "Control Center",
                    detail: "Open Control Center, tap + to edit it, add a control, and choose Shortcut.",
                    systemImage: "switch.2"
                )
                DocRow(
                    title: "Automations",
                    detail: "In the Shortcuts app's Automation tab, run one at a time of day, or when you arrive home. It only runs while the iPhone is unlocked.",
                    systemImage: "clock.arrow.2.circlepath"
                )
            } header: {
                Text("Run It From Anywhere")
            }

            Section {
                Text("Check a server's disk space:")
                GuideCommand("df -h /")
                Text("See what's running in Docker:")
                GuideCommand("docker ps --format '{{.Names}}: {{.Status}}'")
                Text("Restart a container:")
                GuideCommand("docker restart plex")
                Text("Wake a sleeping Mac from an always-on machine (see the Wake on LAN guide):")
                GuideCommand("wakeonlan aa:bb:cc:dd:ee:ff")
            } header: {
                Text("Ideas")
            }

            Section {
                DocRow(
                    title: "Unlocked Only",
                    detail: "Quick actions don't run from the Lock Screen. Siri asks you to unlock first, and automations only work while the iPhone is unlocked.",
                    systemImage: "lock.iphone"
                )
                DocRow(
                    title: "Trusted Machines Only",
                    detail: "A shortcut never trusts a new or changed server key, since there's nobody to check it. If a machine's key changes, open it in Terminal to check and trust the new one.",
                    systemImage: "checkmark.shield"
                )
                DocRow(
                    title: "Your Saved Command Only",
                    detail: "A shortcut runs the command you saved, exactly as saved. It can't send a different one. Edit the snippet in Unibrow to change it.",
                    systemImage: "curlybraces"
                )
                DocRow(
                    title: "Keep It Quick",
                    detail: "Shortcuts can give up on actions that take a long time. For long jobs, start them in the background, for example with nohup or a systemd service.",
                    systemImage: "timer"
                )
                DocRow(
                    title: "Output",
                    detail: "What the command prints goes to the shortcut, with color codes taken out. Past 200,000 characters, only the last 200,000 are kept. Siri and the dialog show only the end.",
                    systemImage: "text.alignleft"
                )
            } header: {
                Text("Good to Know")
            }
        }
    }
}

// MARK: - Building blocks

/// A guide's page: a grouped list titled after the guide.
private struct GuidePage<Content: View>: View {
    let guide: Guide
    let content: Content

    init(_ guide: Guide, @ViewBuilder content: () -> Content) {
        self.guide = guide
        self.content = content()
    }

    var body: some View {
        List {
            content
        }
        .listStyle(.insetGrouped)
        .navigationTitle(guide.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A row that opens a guide.
private struct GuideLink: View {
    let guide: Guide

    init(_ guide: Guide) {
        self.guide = guide
    }

    var body: some View {
        NavigationLink {
            guide.page
        } label: {
            Label(guide.title, systemImage: guide.systemImage)
        }
    }
}

/// A numbered step. The text can use Markdown, like **bold** for the names
/// of settings.
private struct GuideStep: View {
    let number: Int
    let text: LocalizedStringKey

    init(_ number: Int, _ text: LocalizedStringKey) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.tint)
                .frame(minWidth: 22)
                .accessibilityHidden(true)
            Text(text)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// A command or lines to paste, with a button that copies them.
private struct GuideCommand: View {
    let command: String
    @State private var copied = false

    init(_ command: String) {
        self.command = command
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(verbatim: command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                UIPasteboard.general.string = command
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copied ? "Copied" : "Copy")
            .sensoryFeedback(.success, trigger: copied) { _, new in new }
        }
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .listRowSeparator(.hidden)
    }
}

#Preview {
    NavigationStack {
        GuidesView()
    }
}
