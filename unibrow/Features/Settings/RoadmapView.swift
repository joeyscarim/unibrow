import SwiftUI

/// Settings → About → Roadmap: ideas planned for the app, grouped by area.
/// Nothing here is promised or dated. Keep it in step with `docs/plans/` and
/// the README's roadmap.
struct RoadmapView: View {
    var body: some View {
        List {
            ForEach(RoadmapArea.all) { area in
                Section {
                    ForEach(area.items) { RoadmapRow(item: $0) }
                } header: {
                    Text(area.title)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Roadmap")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RoadmapRow: View {
    let item: RoadmapItem

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                Text(item.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: item.systemImage)
        }
        .padding(.vertical, 2)
    }
}

private struct RoadmapArea: Identifiable {
    let title: String
    let items: [RoadmapItem]

    var id: String { title }

    static let all: [RoadmapArea] = [
        RoadmapArea(title: "Machines", items: [
            RoadmapItem(
                title: "Machines Tab",
                detail: "One entry per computer, with its file shares and SSH login together, instead of a separate Files and Terminal connection.",
                systemImage: "desktopcomputer"
            ),
            RoadmapItem(
                title: "Several Addresses per Machine",
                detail: "For example a home address and a Tailscale address, using whichever one is reachable.",
                systemImage: "point.3.connected.trianglepath.dotted"
            ),
            RoadmapItem(
                title: "SSH Keys",
                detail: "Sign in with a key instead of a password.",
                systemImage: "key"
            ),
        ]),
        RoadmapArea(title: "Files", items: [
            RoadmapItem(
                title: "Browse over SFTP",
                detail: "Open computers that only have SSH, with no file sharing set up.",
                systemImage: "folder.badge.gearshape"
            ),
            RoadmapItem(
                title: "Direct Transfers",
                detail: "Send To runs rsync on the source computer, so files go straight between machines instead of through the phone.",
                systemImage: "arrow.left.arrow.right"
            ),
            RoadmapItem(
                title: "Transfer Queue",
                detail: "Send whole folders, see every transfer in one place, and resume ones that stopped.",
                systemImage: "list.bullet.rectangle"
            ),
            RoadmapItem(
                title: "Search",
                detail: "Find files across your shares.",
                systemImage: "magnifyingglass"
            ),
            RoadmapItem(
                title: "Favorites and Recents",
                detail: "Quick access to the folders and servers you use most.",
                systemImage: "star"
            ),
        ]),
        RoadmapArea(title: "Video", items: [
            RoadmapItem(
                title: "Switch VLC for MPV",
                detail: "Play the formats Apple's player can't using MPV instead of VLC.",
                systemImage: "play.rectangle.on.rectangle"
            ),
            RoadmapItem(
                title: "Audio Track Picker",
                detail: "Choose the language for videos with more than one audio track.",
                systemImage: "waveform"
            ),
            RoadmapItem(
                title: "Subtitle Files",
                detail: "Load .srt files that sit next to a video.",
                systemImage: "captions.bubble"
            ),
            RoadmapItem(
                title: "Jellyfin",
                detail: "Browse and stream from your Jellyfin media server.",
                systemImage: "tv"
            ),
        ]),
        RoadmapArea(title: "Terminal", items: [
            RoadmapItem(
                title: "Terminal Settings",
                detail: "Font size and other options for the terminal.",
                systemImage: "textformat.size"
            ),
            RoadmapItem(
                title: "Mosh",
                detail: "Shell sessions that survive flaky networks and switching between Wi-Fi and cellular.",
                systemImage: "antenna.radiowaves.left.and.right"
            ),
        ]),
    ]
}

private struct RoadmapItem: Identifiable {
    let title: String
    let detail: String
    let systemImage: String

    var id: String { title }
}
