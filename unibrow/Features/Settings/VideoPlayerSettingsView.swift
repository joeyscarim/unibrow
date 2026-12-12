import SwiftUI

/// Settings → Files → Video Player, grouped by the player each setting
/// applies to: AirPlay for Apple's player, subtitles for VLC.
struct VideoPlayerSettingsView: View {
    static let allowAirPlayKey = "video_allow_airplay"

    @AppStorage(SubtitleDefault.storageKey) private var subtitleDefault = SubtitleDefault.automatic.rawValue
    @AppStorage(Self.allowAirPlayKey) private var allowAirPlay = false

    var body: some View {
        List {
            Section {
                Toggle(isOn: $allowAirPlay) {
                    Label("AirPlay", systemImage: "airplayvideo")
                }
            } header: {
                Text("Apple Player · MP4, MOV, M4V")
            } footer: {
                Text("Lets these videos play on an Apple TV or AirPlay display. If Apple's player can't open a file, it opens in VLC instead.")
            }

            Section {
                Picker(selection: $subtitleDefault) {
                    ForEach(SubtitleDefault.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                } label: {
                    Label("Subtitles", systemImage: "captions.bubble")
                }
            } header: {
                Text("VLC · MKV, AVI and Others")
            } footer: {
                Text("Automatic shows the subtitles a video marks as default. You can still turn them on or off from the player. VLC can't use AirPlay, so these videos stay on this device.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Video Player")
        .navigationBarTitleDisplayMode(.inline)
    }
}
