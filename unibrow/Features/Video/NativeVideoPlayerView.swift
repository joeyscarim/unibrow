import SwiftUI
import AVKit
import Combine

/// Apple's own video player, streaming off the share through
/// `RemoteAssetResourceLoader`. Calls `onUnsupported` if AVFoundation can't play
/// the file, so the caller can switch to VLC.
struct NativeVideoPlayerView: View {
    let smbStore: SMBStore
    let item: SMBItem
    let onUnsupported: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = NativePlayerModel()

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if let player = model.player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea()
                } else if let errorMessage = model.errorMessage {
                    ContentUnavailableView(
                        "Unable to Play Video",
                        systemImage: "video.slash",
                        description: Text(errorMessage)
                    )
                    .foregroundStyle(.white)
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            await model.load(item: item, store: smbStore)
        }
        .onChange(of: model.isUnsupported) { _, isUnsupported in
            if isUnsupported { onUnsupported() }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            model.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

@MainActor
final class NativePlayerModel: ObservableObject {
    @Published private(set) var player: AVPlayer?
    @Published private(set) var isUnsupported = false
    @Published private(set) var errorMessage: String?

    private var loader: RemoteAssetResourceLoader?
    private var statusObservation: AnyCancellable?

    func load(item: SMBItem, store: SMBStore) async {
        do {
            let loader = try store.makeVideoResourceLoader(for: item)
            self.loader = loader
            let asset = loader.makeAsset()

            // Codecs or containers AVFoundation can't handle go to VLC instead.
            guard try await asset.load(.isPlayable) else {
                isUnsupported = true
                return
            }
            guard !Task.isCancelled else { return }

            let playerItem = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: playerItem)
            // AirPlay video is off unless turned on in Settings → Files → Video Player.
            player.allowsExternalPlayback = UserDefaults.standard.bool(forKey: VideoPlayerSettingsView.allowAirPlayKey)

            statusObservation = playerItem.publisher(for: \.status)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] status in
                    if status == .failed { self?.fallBackToVLC() }
                }

            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)

            self.player = player
            player.play()
        } catch SMBStoreError.notConnected {
            errorMessage = SMBStoreError.notConnected.localizedDescription
        } catch {
            // Loading failed in AVFoundation (not a lost connection): let VLC try.
            isUnsupported = true
        }
    }

    func stop() {
        player?.pause()
        statusObservation = nil
        loader?.invalidate()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func fallBackToVLC() {
        stop()
        player = nil
        isUnsupported = true
    }
}
