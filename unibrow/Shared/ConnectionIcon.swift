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

    var id: String { rawValue }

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
                    .fill(color.color.gradient)
                Image(systemName: name)
                    .font(.system(size: size * 0.5, weight: .medium))
                    .foregroundStyle(.white)
            case .logo(let logo, let color):
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(color.color.gradient)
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
        ConnectionIconView(icon: .logo(.bazzite, color: .purple))
        ConnectionIconView(icon: .symbol(name: "server.rack", color: .blue))
        ConnectionIconView(icon: .emoji("🍓"))
        ConnectionIconView(icon: .emoji("🍓"), size: 80)
    }
}
