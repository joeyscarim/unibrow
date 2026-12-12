import SwiftUI

/// Settings → Files → Video Player: subtitles and AirPlay.
struct VideoPlayerSettingsView: View {
    static let allowAirPlayKey = "video_allow_airplay"

    @AppStorage(SubtitleDefault.storageKey) private var subtitleDefault = SubtitleDefault.automatic.rawValue
    @AppStorage(Self.allowAirPlayKey) private var allowAirPlay = false

    var body: some View {
        List {
            Section {
                Picker(selection: $subtitleDefault) {
                    ForEach(SubtitleDefault.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                } label: {
                    Label("Subtitles", systemImage: "captions.bubble")
                }
            } footer: {
                Text("Automatic shows the subtitles a video marks as default. You can still turn them on or off from the player.")
            }

            Section {
                Toggle(isOn: $allowAirPlay) {
                    Label("AirPlay", systemImage: "airplayvideo")
                }
            } footer: {
                Text("Lets Apple's video player send video to an Apple TV or AirPlay display. Videos that play in VLC stay on this device.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Video Player")
        .navigationBarTitleDisplayMode(.inline)
    }
}
