import AVFoundation
import Foundation
import MediaPlayer
import Observation
import UIKit
import YTMCore

@MainActor
@Observable
final class AudioPlayerManager {
    let api: InnerTubeClient

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var itemStatusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var resolveTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?

    private let artworkCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 20 * 1024 * 1024 // 20 MB cap for iPhone XR
        return cache
    }()

    private var activeStream: ResolvedAudioStream?
    private var didAttemptHLSFallback = false
    private var currentArtwork: MPMediaItemArtwork?

    private(set) var queue: [Track] = []
    private(set) var currentIndex: Int? = nil
    private(set) var isPlaying = false
    private(set) var isLoadingStream = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var errorMessage: String? = nil

    var currentTrack: Track? {
        guard let idx = currentIndex, queue.indices.contains(idx) else { return nil }
        return queue[idx]
    }

    var hasNext: Bool {
        guard let idx = currentIndex else { return false }
        return idx + 1 < queue.count
    }

    var hasPrevious: Bool {
        guard let idx = currentIndex else { return false }
        return idx > 0 || currentTime > 3.0
    }

    init(api: InnerTubeClient = InnerTubeClient()) {
        self.api = api
        player.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        observePlaybackTime()
        observeAudioNotifications()
    }

    func play(track: Track, in tracks: [Track]) {
        queue = tracks
        if let idx = tracks.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
        } else {
            queue.insert(track, at: 0)
            currentIndex = 0
        }
        loadAndPlay(track: track)
    }

    func playTrack(at index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        loadAndPlay(track: queue[index])
    }

    func playNext() {
        guard let idx = currentIndex, idx + 1 < queue.count else { return }
        currentIndex = idx + 1
        loadAndPlay(track: queue[idx + 1])
    }

    func playPrevious() {
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard let idx = currentIndex, idx > 0 else {
            seek(to: 0)
            return
        }
        currentIndex = idx - 1
        loadAndPlay(track: queue[idx - 1])
    }

    func shuffleQueue() {
        guard queue.count > 1 else { return }
        if let current = currentTrack {
            let others = queue.filter { $0.id != current.id }
            let shuffled = DitheredShuffle.shuffle(others, previousArtist: current.artist)
            queue = [current] + shuffled
            currentIndex = 0
        } else {
            queue = DitheredShuffle.shuffle(queue)
        }
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, max(duration, seconds)))
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target) { [weak self] _ in
            Task { @MainActor in
                self?.currentTime = clamped
                self?.updateNowPlayingInfo()
            }
        }
    }

    // MARK: - Stream Resolution & Playback

    private func loadAndPlay(track: Track) {
        resolveTask?.cancel()
        artworkTask?.cancel()
        itemStatusObserver = nil

        errorMessage = nil
        isLoadingStream = true
        currentTime = 0
        duration = track.durationSeconds
        activeStream = nil
        didAttemptHLSFallback = false
        currentArtwork = nil

        updateNowPlayingInfo()
        loadArtworkForLockScreen(url: track.artworkURL, trackId: track.id)

        resolveTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = try await self.api.resolveAudioStream(videoId: track.id)
                guard !Task.isCancelled else { return }

                self.activeStream = stream
                if stream.durationSeconds > 0 {
                    self.duration = stream.durationSeconds
                }
                self.startPlayback(url: stream.primaryURL, userAgent: stream.userAgent)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingStream = false
                self.isPlaying = false
                self.errorMessage = error.localizedDescription
                self.updateNowPlayingInfo()
            }
        }
    }

    private func startPlayback(url: URL, userAgent: String) {
        let headers = ["User-Agent": userAgent]
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)

        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor in
                guard let self else { return }
                switch observedItem.status {
                case .readyToPlay:
                    self.isLoadingStream = false
                    let itemSeconds = observedItem.duration.seconds
                    if itemSeconds.isFinite && itemSeconds > 0 {
                        self.duration = itemSeconds
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.handlePlaybackFailure(error: observedItem.error)
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    private func handlePlaybackFailure(error: Error?) {
        if !didAttemptHLSFallback,
           let stream = activeStream,
           let hlsURL = stream.hlsFallbackURL {
            didAttemptHLSFallback = true
            startPlayback(url: hlsURL, userAgent: stream.userAgent)
            return
        }

        isLoadingStream = false
        isPlaying = false
        errorMessage = error?.localizedDescription ?? "Playback failed."
        updateNowPlayingInfo()
    }

    // MARK: - Audio Session, Interruptions & Remote Controls

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            errorMessage = "Audio session error: \(error.localizedDescription)"
        }
    }

    private func configureRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.isPlaying { self.togglePlayPause() }
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying { self.togglePlayPause() }
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.togglePlayPause()
            }
            return .success
        }

        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playNext()
            }
            return .success
        }

        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playPrevious()
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                self?.seek(to: positionEvent.positionTime)
            }
            return .success
        }
    }

    private func observePlaybackTime() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                if time.seconds.isFinite {
                    self.currentTime = time.seconds
                }
            }
        }
    }

    private func observeAudioNotifications() {
        let center = NotificationCenter.default

        endObserver = center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self,
                      let finishedItem = notification.object as? AVPlayerItem,
                      finishedItem === self.player.currentItem
                else { return }

                if self.hasNext {
                    self.playNext()
                } else {
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                }
            }
        }

        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType)
            else { return }

            let rawOptions = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)

            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    self.player.pause()
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                case .ended:
                    if options.contains(.shouldResume) {
                        self.player.play()
                        self.isPlaying = true
                        self.updateNowPlayingInfo()
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let rawReason = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
            else { return }

            if reason == .oldDeviceUnavailable {
                Task { @MainActor in
                    guard let self else { return }
                    self.player.pause()
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func loadArtworkForLockScreen(url: URL?, trackId: String) {
        guard let url else { return }

        if let cached = artworkCache.object(forKey: url as NSURL) {
            currentArtwork = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            updateNowPlayingInfo()
            return
        }

        artworkTask = Task { [weak self] in
            guard let self else { return }
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled,
                  let image = UIImage(data: data)
            else { return }

            let cost = data.count
            self.artworkCache.setObject(image, forKey: url as NSURL, cost: cost)
            guard self.currentTrack?.id == trackId else { return }
            self.currentArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.updateNowPlayingInfo()
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let album = track.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if let artwork = currentArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
