import SwiftUI

/// What the user picked for a connection's Local/Remote tag.
enum ConnectionLocationSetting: String, Codable, CaseIterable, Identifiable {
    /// Work it out from the address.
    case automatic
    case local
    case remote

    var id: String { rawValue }

    func resolved(host: String) -> ConnectionLocation {
        switch self {
        case .automatic: ConnectionLocation(host: host)
        case .local: .local
        case .remote: .remote
        }
    }
}

/// Whether a server address is on the local network or out on the internet.
enum ConnectionLocation {
    case local
    case remote

    init(host rawHost: String) {
        var host = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "smb://", with: "")
        host = String(host.split(separator: "/").first ?? "")
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))

        self = Self.isLocal(host) ? .local : .remote
    }

    var title: String {
        switch self {
        case .local: "Local"
        case .remote: "Remote"
        }
    }

    var systemImage: String {
        switch self {
        case .local: "house.fill"
        case .remote: "globe"
        }
    }

    private static func isLocal(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }

        // Bonjour names, plain machine names, and common home-network suffixes.
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan")
            || host.hasSuffix(".home") || host.hasSuffix(".internal") || !host.contains(".") && !host.contains(":") {
            return true
        }

        // IPv6: loopback, link-local (fe80::/10) and unique-local (fc00::/7).
        if host.contains(":") {
            return host == "::1" || host.hasPrefix("fe8") || host.hasPrefix("fe9")
                || host.hasPrefix("fea") || host.hasPrefix("feb")
                || host.hasPrefix("fc") || host.hasPrefix("fd")
        }

        // IPv4 private, loopback and link-local ranges.
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else {
            return false // a domain name like nas.example.com
        }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254):
            return true
        case (172, 16...31):
            return true
        default:
            return false
        }
    }
}

/// A small "Local" / "Remote" tag at the start of a machine row's labels line.
/// Words rather than a house or globe: a house already means a home folder in Files.
struct ConnectionLocationBadge: View {
    let host: String
    var setting: ConnectionLocationSetting = .automatic

    var body: some View {
        let location = setting.resolved(host: host)

        CapsuleTag(text: location.title)
            .accessibilityLabel("\(location.title) connection")
    }
}

/// Form row for choosing a connection's Local/Remote tag. "Automatic" shows
/// what it worked out from the address.
struct ConnectionLocationPicker: View {
    @Binding var setting: ConnectionLocationSetting
    let host: String

    var body: some View {
        Picker(selection: $setting) {
            Text("Automatic (\(ConnectionLocation(host: host).title))")
                .tag(ConnectionLocationSetting.automatic)
            Label(ConnectionLocation.local.title, systemImage: ConnectionLocation.local.systemImage)
                .tag(ConnectionLocationSetting.local)
            Label(ConnectionLocation.remote.title, systemImage: ConnectionLocation.remote.systemImage)
                .tag(ConnectionLocationSetting.remote)
        } label: {
            Label("Network", systemImage: "network")
        }
        .pickerStyle(.menu)
    }
}
