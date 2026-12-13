import SwiftUI
import AVKit
import Combine

/// Apple's own video player, streaming off the share through
/// `RemoteAssetResourceLoader`. Calls `onUnsupported` if AVFoundation can't play
/// the file, so the caller can switch to VLC, and `onEnded` when a video
/// plays to the end. Changing `item` swaps the video in the same player, which
/// keeps an AirPlay connection going.
struct NativeVideoPlayerView: View {
    let smbStore: SMBStore
    let item: SMBItem
    let replayCount: Int
    let onEnded: () -> Void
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
                    if model.isLoading {
                        ProgressView()
                            .controlSize(.large)
                            .tint(.white)
                            .allowsHitTesting(false)
                    }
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
        .task(id: item.id) {
            await model.load(item: item, store: smbStore)
        }
        .onChange(of: model.isUnsupported) { _, isUnsupported in
            if isUnsupported { onUnsupported() }
        }
        .onChange(of: model.endCount) {
            onEnded()
        }
        .onChange(of: replayCount) {
            model.replay()
        }
        .onDisappear {
            model.stop()
        }
    }
}

@MainActor
final class NativePlayerModel: ObservableObject {
    @Published private(set) var player: AVPlayer?
    @Published private(set) var isUnsupported = false
    @Published private(set) var isLoading = false
    /// Goes up each time a video plays to the end, including a second time
    /// after you scrub back, so every ending is noticed.
    @Published private(set) var endCount = 0
    @Published private(set) var errorMessage: String?

    private var loader: RemoteAssetResourceLoader?
    private var itemObservations: Set<AnyCancellable> = []

    /// Plays `item`. The first call makes the player; later calls swap the
    /// new video into it.
    func load(item: SMBItem, store: SMBStore) async {
        isLoading = true
        // A newer load (the next video) takes over the spinner when this one is cancelled.
        defer { if !Task.isCancelled { isLoading = false } }

        do {
            let loader = try store.makeVideoResourceLoader(for: item)
            let asset = loader.makeAsset()

            // Codecs or containers AVFoundation can't handle go to VLC instead.
            guard try await asset.load(.isPlayable) else {
                loader.invalidate()
                isUnsupported = true
                return
            }
            guard !Task.isCancelled else {
                loader.invalidate()
                return
            }

            let playerItem = AVPlayerItem(asset: asset)
            observe(playerItem)

            let previousLoader = self.loader
            self.loader = loader

            if let player {
                player.replaceCurrentItem(with: playerItem)
                player.play()
            } else {
                let player = AVPlayer(playerItem: playerItem)
                // AirPlay video is off unless turned on in Settings → Video Player.
                player.allowsExternalPlayback = UserDefaults.standard.bool(forKey: VideoPlayerSettingsView.allowAirPlayKey)
                self.player = player
                player.play()
            }
            previousLoader?.invalidate()
        } catch SMBStoreError.notConnected {
            stop()
            player = nil
            errorMessage = SMBStoreError.notConnected.localizedDescription
        } catch {
            // Loading failed in AVFoundation (not a lost connection): let VLC try.
            isUnsupported = true
        }
    }

    /// Plays the current video again from the start (Repeat Video).
    func replay() {
        guard let player else { return }
        player.seek(to: .zero)
        player.play()
    }

    func stop() {
        player?.pause()
        itemObservations.removeAll()
        loader?.invalidate()
    }

    private func observe(_ playerItem: AVPlayerItem) {
        itemObservations.removeAll()

        playerItem.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                if status == .failed { self?.fallBackToVLC() }
            }
            .store(in: &itemObservations)

        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.endCount += 1 }
            .store(in: &itemObservations)
    }

    private func fallBackToVLC() {
        stop()
        player = nil
        isUnsupported = true
    }
}
