import SwiftUI

/// Settings → Video Player: Autoplay Next and Repeat for both players, then
/// the settings for each player: AirPlay for Apple's player, subtitles for VLC.
struct VideoPlayerSettingsView: View {
    static let allowAirPlayKey = "video_allow_airplay"
    static let autoplayNextKey = "video_autoplay_next"

    @AppStorage(SubtitleDefault.storageKey) private var subtitleDefault = SubtitleDefault.automatic.rawValue
    @AppStorage(Self.allowAirPlayKey) private var allowAirPlay = false
    @AppStorage(Self.autoplayNextKey) private var autoplayNext = false
    @AppStorage(VideoRepeatMode.storageKey) private var repeatMode = VideoRepeatMode.off.rawValue

    var body: some View {
        List {
            Section {
                Toggle(isOn: $autoplayNext) {
                    Label("Autoplay Next Video", systemImage: "play.square.stack")
                }
                .onChange(of: autoplayNext) { _, isOn in
                    // Folder repeat loops what autoplay plays, so it goes with it.
                    if !isOn, repeatMode == VideoRepeatMode.folder.rawValue {
                        repeatMode = VideoRepeatMode.off.rawValue
                    }
                }

                Picker(selection: $repeatMode) {
                    ForEach(VideoRepeatMode.options(autoplayNext: autoplayNext)) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                } label: {
                    Label("Repeat", systemImage: repeatMode == VideoRepeatMode.video.rawValue ? "repeat.1" : "repeat")
                }
            } header: {
                Text("General")
            } footer: {
                Text(autoplayNext
                    ? "When a video ends, the next one in the folder or gallery starts, in the order shown. Repeat Video plays the same video again, and Repeat Folder starts over after the last one."
                    : "When a video ends, the next one in the folder or gallery starts, in the order shown. Repeat Video plays the same video again. Turn on Autoplay to repeat a whole folder.")
            }

            Section {
                Toggle(isOn: $allowAirPlay) {
                    Label("AirPlay", systemImage: "airplayvideo")
                }
            } header: {
                Text("Apple Player")
            } footer: {
                Text("Plays MP4, MOV and M4V videos. AirPlay lets them play on an Apple TV or AirPlay display. If Apple's player can't open a file, it opens in VLC instead.")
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
                Text("VLC Player")
            } footer: {
                Text("Plays MKV, AVI and every other video. Automatic shows the subtitles a video marks as default, and you can still turn them on or off from the player. VLC can't use AirPlay, so these videos stay on this device.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Video Player")
        .navigationBarTitleDisplayMode(.inline)
    }
}
