import SwiftUI
import AVFoundation
import Combine
import VLCKit

/// Full-screen video player backed by VLC. The video streams straight off the
/// SMB share (see `SMBFileInputStream`), so playback starts right away and
/// formats like MKV and AVI work too.
struct VideoPlayerView: View {
    let smbStore: SMBStore
    let item: SMBItem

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
            UIApplication.shared.isIdleTimerDisabled = true
            model.start { try smbStore.makeVideoStream(for: item) }
            scheduleHideControls()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            model.stop()
            UIApplication.shared.isIdleTimerDisabled = false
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
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close")

            Text(item.name)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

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

    var fraction: Double {
        lengthMs > 0 ? min(max(Double(currentMs) / Double(lengthMs), 0), 1) : 0
    }

    private let player = VLCMediaPlayer()
    private var makeStream: (() throws -> InputStream)?
    private var pollTimer: Timer?
    private var hasStarted = false
    private var isBuffering = true

    override init() {
        super.init()
        player.drawable = videoView
        player.delegate = self
    }

    /// Starts playback. `makeStream` is called again for a replay, because VLC
    /// closes the stream when a video finishes and a closed stream can't reopen.
    func start(makeStream: @escaping () throws -> InputStream) {
        self.makeStream = makeStream
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        playFromBeginning()

        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        player.stop()
        player.media = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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

    private func playFromBeginning() {
        guard let makeStream else { return }
        do {
            guard let media = VLCMedia(stream: try makeStream()) else {
                errorMessage = "Couldn't open this video."
                return
            }
            hasEnded = false
            hasStarted = false
            isBuffering = true
            currentMs = 0
            errorMessage = nil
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
}

private struct VLCVideoSurface: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
