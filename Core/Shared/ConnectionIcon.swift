import SwiftUI

/// A user-chosen badge for a saved connection. New icons are always `.logo`; `.symbol` and `.emoji`
/// remain so icons saved by earlier builds still decode and render.
enum ConnectionIcon: Codable, Hashable {
    case symbol(name: String, color: ConnectionIconColor)
    case emoji(String)
    /// The host's OS logo (or a generic glyph) on a chosen background.
    case logo(OSLogo, color: ConnectionIconColor)

    static let terminalDefault = ConnectionIcon.logo(.terminal, color: .gray)
    static let filesDefault = ConnectionIcon.logo(.folder, color: .blue)
}

/// Host OS logos (plus each tab's generic glyph). Linux (Tux) is from Simple Icons (CC0);
/// Bazzite is the project's own white distributor logo (Apache-2.0).
enum OSLogo: String, Codable, CaseIterable, Hashable, Identifiable {
    case terminal, folder, apple, linux, bazzite

    /// Choices offered for each tab; the first is that tab's generic option.
    static let terminalChoices: [OSLogo] = [.terminal, .apple, .linux, .bazzite]
    static let filesChoices: [OSLogo] = [.folder, .apple, .linux, .bazzite]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .terminal, .folder: "Generic"
        case .apple: "macOS"
        case .linux: "Linux"
        case .bazzite: "Bazzite"
        }
    }

    var image: Image {
        switch self {
        case .terminal: Image(systemName: "apple.terminal")
        case .folder: Image(systemName: "folder.fill")
        case .apple: Image(systemName: "apple.logo")
        case .linux: Image("LogoLinux")
        case .bazzite: Image("LogoBazzite")
        }
    }
}

enum ConnectionIconColor: String, Codable, CaseIterable, Hashable, Identifiable {
    case black, gray, blue, teal, green, yellow, orange, red, pink, purple, indigo
    /// Purple to blue, like Bazzite's branding.
    case bazzite

    var id: String { rawValue }

    var name: String {
        rawValue.capitalized
    }

    /// What tiles and swatches are filled with.
    var fill: AnyShapeStyle {
        switch self {
        case .bazzite:
            AnyShapeStyle(
                LinearGradient(
                    colors: [Self.bazzitePurple, Self.bazziteBlue],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        default:
            AnyShapeStyle(color.gradient)
        }
    }

    // Sampled from bazzite.gg: the logo's purple and the page's blue.
    private static let bazzitePurple = Color(red: 0x92 / 255, green: 0x4E / 255, blue: 0xDD / 255)
    private static let bazziteBlue = Color(red: 0x23 / 255, green: 0x56 / 255, blue: 0xB1 / 255)

    /// A single color standing in for this background (the gradient's midpoint for Bazzite).
    var color: Color {
        switch self {
        case .black: Color(white: 0.12)
        case .gray: .gray
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        case .yellow: .yellow
        case .orange: .orange
        case .red: .red
        case .pink: .pink
        case .purple: .purple
        case .indigo: .indigo
        case .bazzite: Color(red: 0x5A / 255, green: 0x52 / 255, blue: 0xC7 / 255)
        }
    }
}

/// Settings-app style rounded tile showing a `ConnectionIcon`.
struct ConnectionIconView: View {
    let icon: ConnectionIcon
    var size: CGFloat = 30

    var body: some View {
        ZStack {
            switch icon {
            case .symbol(let name, let color):
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(color.fill)
                Image(systemName: name)
                    .font(.system(size: size * 0.5, weight: .medium))
                    .foregroundStyle(.white)
            case .logo(let logo, let color):
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(color.fill)
                logo.image
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.medium)
                    .foregroundStyle(.white)
                    .frame(width: size * 0.56, height: size * 0.56)
            case .emoji(let emoji):
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                Text(emoji)
                    .font(.system(size: size * 0.62))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

#Preview {
    HStack {
        ConnectionIconView(icon: .terminalDefault)
        ConnectionIconView(icon: .logo(.apple, color: .black))
        ConnectionIconView(icon: .logo(.linux, color: .yellow))
        ConnectionIconView(icon: .logo(.bazzite, color: .bazzite))
        ConnectionIconView(icon: .symbol(name: "server.rack", color: .blue))
        ConnectionIconView(icon: .emoji("🍓"))
        ConnectionIconView(icon: .emoji("🍓"), size: 80)
    }
}
