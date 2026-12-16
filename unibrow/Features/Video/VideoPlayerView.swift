import SwiftUI
import AVFoundation
import Combine
import VLCKit

/// Plays a video from the share. MP4/MOV/M4V use Apple's own player first;
/// anything it can't handle (other formats, or a codec it can't decode) falls
/// back to VLC. Both stream straight off the share with nothing saved to disk.
///
/// When a video ends: Repeat Video plays it again; otherwise, with Autoplay
/// Next on, the next video in `playlist` starts (back to the first with Repeat
/// Folder), picking Apple's player or VLC again for each file.
struct VideoPlayerView: View {
    let smbStore: SMBStore
    let playlist: [SMBItem]

    @AppStorage(VideoPlayerSettingsView.autoplayNextKey) private var autoplayNext = false
    @AppStorage(VideoRepeatMode.storageKey) private var repeatMode = VideoRepeatMode.off.rawValue
    @State private var item: SMBItem
    @State private var usesVLC: Bool
    /// Goes up to tell the player to play its video again from the start.
    @State private var replayCount = 0
    /// How far the player has been pulled down to close it.
    @State private var dismissDragOffset: CGFloat = 0
    @Environment(\.dismiss) private var dismiss

    init(smbStore: SMBStore, item: SMBItem, playlist: [SMBItem] = []) {
        self.smbStore = smbStore
        self.playlist = playlist
        _item = State(initialValue: item)
        _usesVLC = State(initialValue: !smbStore.canPlayNatively(item.name))
    }

    var body: some View {
        // The audio session and idle timer live here rather than in each
        // player, so switching players between videos can't turn them off
        // after the next player has turned them on.
        ZStack {
            if usesVLC {
                VLCVideoPlayerView(smbStore: smbStore, item: item, replayCount: replayCount, onEnded: videoEnded)
            } else {
                NativeVideoPlayerView(smbStore: smbStore, item: item, replayCount: replayCount, onEnded: videoEnded) {
                    usesVLC = true
                }
            }
        }
        // Pull down anywhere to close, in either player: the video follows
        // your finger and shrinks a little, and the folder shows through
        // behind it, like closing a photo.
        .scaleEffect(1 - min(dismissDragOffset / 1500, 0.15))
        .offset(y: dismissDragOffset)
        .gesture(
            PullDownGesture(
                isEnabled: true,
                onChanged: { dismissDragOffset = $0 },
                onEnded: { translation, predicted in
                    if translation > 120 || predicted > 220 {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                            dismissDragOffset = 0
                        }
                    }
                }
            )
        )
        .background {
            Color.black
                .opacity(1 - min(dismissDragOffset / 500, 0.55))
                .ignoresSafeArea()
        }
        .presentationBackground(.clear)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func videoEnded() {
        let mode = VideoRepeatMode.effective(rawValue: repeatMode, autoplayNext: autoplayNext)
        if mode == .video {
            replayCount += 1
        } else if autoplayNext {
            playNext(wrapping: mode == .folder)
        }
    }

    /// Moves on to the video after this one. After the last video it goes back
    /// to the first when `wrapping`, and otherwise stays where it is.
    private func playNext(wrapping: Bool) {
        guard let index = playlist.firstIndex(where: { $0.id == item.id }) else {
            // Not in the list (shouldn't happen): with Repeat Folder, just loop it.
            if wrapping { replayCount += 1 }
            return
        }
        let nextIndex = index + 1 < playlist.count ? index + 1 : (wrapping ? 0 : nil)
        guard let nextIndex else { return }

        let next = playlist[nextIndex]
        if next.id == item.id {
            // The only video in the folder: play it again.
            replayCount += 1
        } else {
            usesVLC = !smbStore.canPlayNatively(next.name)
            item = next
        }
    }
}

/// Full-screen video player backed by VLC. The video streams straight off the
/// server (see `RemoteFileInputStream`), so playback starts right away and
/// formats like MKV and AVI work too.
struct VLCVideoPlayerView: View {
    let smbStore: SMBStore
    let item: SMBItem
    let replayCount: Int
    let onEnded: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = VLCPlayerModel()
    @State private var showsControls = true
    @State private var scrubFraction: Double?
    @State private var hideControlsTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VLCVideoSurface(view: model.videoView)
                .ignoresSafeArea()

            // Tapping anywhere outside the buttons shows or hides the controls.
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { toggleControls() }

            if let errorMessage = model.errorMessage {
                ContentUnavailableView(
                    "Unable to Play Video",
                    systemImage: "video.slash",
                    description: Text(errorMessage)
                )
                .foregroundStyle(.white)
            } else if model.isLoading {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .allowsHitTesting(false)
            }

            if showsControls || model.errorMessage != nil {
                controls
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .onAppear {
            startPlaying(item)
            scheduleHideControls()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            model.stop()
        }
        // The next video in the folder, when Autoplay Next moves on.
        .onChange(of: item.id) {
            startPlaying(item)
        }
        .onChange(of: replayCount) {
            model.replay()
        }
        .onChange(of: model.hasEnded) { _, hasEnded in
            if hasEnded { onEnded() }
        }
        .onChange(of: model.isPlaying) { _, isPlaying in
            if isPlaying {
                scheduleHideControls()
            } else {
                hideControlsTask?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) { showsControls = true }
            }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            if model.errorMessage == nil && !model.isLoading {
                transportButtons
            }
            Spacer(minLength: 0)
            if model.errorMessage == nil {
                scrubber
            }
        }
        .background {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 140)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 160)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .playerCircleButton()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")

            Text(item.name)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer(minLength: 0)

            if !model.subtitleTracks.isEmpty {
                subtitleMenu
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var subtitleMenu: some View {
        Menu {
            Picker(
                "Subtitles",
                selection: Binding(
                    get: { model.selectedSubtitleID ?? Self.subtitlesOffTag },
                    set: { id in
                        model.selectSubtitle(id: id == Self.subtitlesOffTag ? nil : id)
                        scheduleHideControls()
                    }
                )
            ) {
                Text("Off").tag(Self.subtitlesOffTag)
                ForEach(model.subtitleTracks) { track in
                    Text(track.name).tag(track.id)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: model.selectedSubtitleID == nil ? "captions.bubble" : "captions.bubble.fill")
                .playerCircleButton()
        }
        .buttonStyle(.plain)
        // Keep the controls up while the menu is open.
        .simultaneousGesture(TapGesture().onEnded { hideControlsTask?.cancel() })
        .accessibilityLabel("Subtitles")
    }

    private static let subtitlesOffTag = "\u{0}off"

    private var transportButtons: some View {
        HStack(spacing: 56) {
            transportButton("gobackward.10", label: "Back 10 seconds", size: 28) {
                model.skip(seconds: -10)
            }
            .disabled(!model.isSeekable)

            transportButton(
                model.hasEnded ? "arrow.counterclockwise" : (model.isPlaying ? "pause.fill" : "play.fill"),
                label: model.hasEnded ? "Replay" : (model.isPlaying ? "Pause" : "Play"),
                size: 44
            ) {
                model.togglePlayPause()
            }

            transportButton("goforward.10", label: "Forward 10 seconds", size: 28) {
                model.skip(seconds: 10)
            }
            .disabled(!model.isSeekable)
        }
        .foregroundStyle(.white)
    }

    private func transportButton(
        _ systemImage: String,
        label: String,
        size: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            scheduleHideControls()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 32, height: size + 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var scrubber: some View {
        let fraction = scrubFraction ?? model.fraction
        let shownMs = Int(fraction * Double(model.lengthMs))

        return VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { scrubFraction ?? model.fraction },
                    set: { scrubFraction = $0 }
                ),
                in: 0...1
            ) { isEditing in
                if isEditing {
                    hideControlsTask?.cancel()
                } else {
                    if let scrubFraction {
                        model.seek(toFraction: scrubFraction)
                    }
                    scrubFraction = nil
                    scheduleHideControls()
                }
            }
            .tint(.white)
            .disabled(!model.isSeekable || model.lengthMs <= 0)

            HStack {
                Text(Self.format(ms: shownMs))
                Spacer()
                Text("-" + Self.format(ms: max(model.lengthMs - shownMs, 0)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.8))
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    // MARK: - Helpers

    private func startPlaying(_ item: SMBItem) {
        model.start { try smbStore.makeVideoStream(for: item) }
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) { showsControls.toggle() }
        if showsControls { scheduleHideControls() }
    }

    /// Hides the controls after a few seconds while the video is playing.
    private func scheduleHideControls() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, model.isPlaying, scrubFraction == nil else { return }
            withAnimation(.easeInOut(duration: 0.3)) { showsControls = false }
        }
    }

    private static func format(ms: Int) -> String {
        let totalSeconds = max(ms, 0) / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - Player model

@MainActor
final class VLCPlayerModel: NSObject, ObservableObject {
    let videoView: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }()

    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = true
    @Published private(set) var hasEnded = false
    @Published private(set) var isSeekable = false
    @Published private(set) var currentMs = 0
    @Published private(set) var lengthMs = 0
    @Published private(set) var errorMessage: String?
    @Published private(set) var subtitleTracks: [SubtitleTrack] = []
    @Published private(set) var selectedSubtitleID: String?

    struct SubtitleTrack: Identifiable, Equatable {
        let id: String
        let name: String
    }

    var fraction: Double {
        lengthMs > 0 ? min(max(Double(currentMs) / Double(lengthMs), 0), 1) : 0
    }

    private let player = VLCMediaPlayer()
    private var makeStream: (() throws -> RemoteFileInputStream)?
    private var currentStream: RemoteFileInputStream?
    private var pollTimer: Timer?
    private var hasStarted = false
    private var isBuffering = true
    /// Set when subtitles are off (from the setting or the menu), so tracks
    /// that show up later, or after a replay, stay off too.
    private var wantsSubtitlesOff = SubtitleDefault.current == .off

    override init() {
        super.init()
        player.drawable = videoView
        player.delegate = self
    }

    /// Starts playback, or switches to another video. `makeStream` is called
    /// again for a replay, because VLC closes the stream when a video finishes
    /// and a closed stream can't reopen.
    func start(makeStream: @escaping () throws -> RemoteFileInputStream) {
        self.makeStream = makeStream
        // Unblock any read on the video being replaced so VLC lets it go.
        currentStream?.cancel()
        lengthMs = 0
        isSeekable = false
        playFromBeginning()

        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        // Unblock any network read first so VLC can stop promptly. The media
        // is left on the player: VLC finishes stopping (and closes the
        // stream) on its own thread after this returns.
        currentStream?.cancel()
        player.stop()
    }

    /// Plays the current video again from the start (Repeat Video).
    func replay() {
        playFromBeginning()
        poll()
    }

    func togglePlayPause() {
        if hasEnded {
            playFromBeginning()
        } else if player.isPlaying {
            player.pause()
        } else {
            player.play()
        }
        poll()
    }

    func skip(seconds: Int) {
        player.jump(withOffset: Int32(seconds * 1000))
        currentMs = min(max(currentMs + seconds * 1000, 0), lengthMs)
    }

    func seek(toFraction fraction: Double) {
        player.position = fraction
        currentMs = Int(fraction * Double(lengthMs))
    }

    /// Shows the subtitle track with `id`, or turns subtitles off for nil.
    func selectSubtitle(id: String?) {
        wantsSubtitlesOff = id == nil
        if let id, let track = player.textTracks.first(where: { $0.trackId == id }) {
            track.isSelectedExclusively = true
        } else {
            player.deselectAllTextTracks()
        }
        refreshSubtitleTracks()
    }

    fileprivate func refreshSubtitleTracks() {
        let tracks = player.textTracks
        if wantsSubtitlesOff, tracks.contains(where: \.isSelected) {
            player.deselectAllTextTracks()
        }
        subtitleTracks = tracks.enumerated().map { index, track in
            SubtitleTrack(id: track.trackId, name: Self.displayName(of: track, number: index + 1))
        }
        selectedSubtitleID = wantsSubtitlesOff ? nil : tracks.first(where: \.isSelected)?.trackId
    }

    private static func displayName(of track: VLCMediaPlayer.Track, number: Int) -> String {
        let name = track.trackName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        if let language = track.language, !language.isEmpty {
            return Locale.current.localizedString(forLanguageCode: language) ?? language
        }
        return "Track \(number)"
    }

    private func playFromBeginning() {
        guard let makeStream else { return }
        do {
            let stream = try makeStream()
            currentStream = stream
            guard let media = VLCMedia(stream: stream) else {
                errorMessage = "Couldn't open this video."
                return
            }
            hasEnded = false
            hasStarted = false
            isBuffering = true
            currentMs = 0
            errorMessage = nil
            subtitleTracks = []
            selectedSubtitleID = nil
            player.media = media
            player.play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func poll() {
        let state = player.state

        isPlaying = player.isPlaying
        isSeekable = player.isSeekable

        if let length = player.media?.length.value?.intValue, length > 0 {
            lengthMs = length
        }
        if let time = player.time.value?.intValue, time > 0 {
            currentMs = time
            hasStarted = true
        }

        switch state {
        case .error:
            errorMessage = "VLC couldn't play this file."
        case .stopped where hasStarted:
            hasEnded = true
            isPlaying = false
            currentMs = lengthMs
        default:
            break
        }

        isLoading = errorMessage == nil && !hasEnded && (!hasStarted || (isBuffering && isPlaying))
    }
}

extension VLCPlayerModel: VLCMediaPlayerDelegate {
    nonisolated func mediaPlayerBufferingChanged(_ progress: Float) {
        Task { @MainActor in
            self.isBuffering = progress < 1
        }
    }

    nonisolated func mediaPlayerTrackAdded(_ trackId: String, with trackType: VLCMedia.TrackType) {
        refreshSubtitles(ifType: trackType)
    }

    nonisolated func mediaPlayerTrackRemoved(_ trackId: String, with trackType: VLCMedia.TrackType) {
        refreshSubtitles(ifType: trackType)
    }

    nonisolated func mediaPlayerTrackUpdated(_ trackId: String, with trackType: VLCMedia.TrackType) {
        refreshSubtitles(ifType: trackType)
    }

    nonisolated func mediaPlayerTrackSelected(_ trackType: VLCMedia.TrackType, selectedId: String, unselectedId: String) {
        refreshSubtitles(ifType: trackType)
    }

    private nonisolated func refreshSubtitles(ifType trackType: VLCMedia.TrackType) {
        guard trackType == .text else { return }
        Task { @MainActor in
            self.refreshSubtitleTracks()
        }
    }
}

private struct VLCVideoSurface: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}


private extension View {
    /// A 44 pt glass circle with a white symbol, the same size as the system
    /// close button the other full-screen viewers use in their toolbars. (The
    /// `.glass` button style pads around the label, which made these bigger.)
    func playerCircleButton() -> some View {
        self
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: Circle())
    }
}
