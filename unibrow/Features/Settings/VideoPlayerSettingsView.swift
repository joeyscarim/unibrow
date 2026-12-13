import SwiftUI

/// Settings → Video Player: Autoplay Next for both players, then the
/// settings for each player: AirPlay for Apple's player, subtitles for VLC.
struct VideoPlayerSettingsView: View {
    static let allowAirPlayKey = "video_allow_airplay"
    static let autoplayNextKey = "video_autoplay_next"

    @AppStorage(SubtitleDefault.storageKey) private var subtitleDefault = SubtitleDefault.automatic.rawValue
    @AppStorage(Self.allowAirPlayKey) private var allowAirPlay = false
    @AppStorage(Self.autoplayNextKey) private var autoplayNext = false

    var body: some View {
        List {
            Section {
                Toggle(isOn: $autoplayNext) {
                    Label("Autoplay Next Video", systemImage: "play.square.stack")
                }
            } footer: {
                Text("When a video ends, the next video in the folder or gallery starts, in the order they're shown. Photos are skipped.")
            }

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
