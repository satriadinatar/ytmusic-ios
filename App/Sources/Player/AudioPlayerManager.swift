import AVFoundation
import Foundation
import MediaPlayer
import Observation
import OSLog
import SwiftUI
import UIKit
import YTMCore

@MainActor
@Observable
final class AudioPlayerManager {
    let api: InnerTubeClient
    let lyricsClient: LyricsClient
    var offlineAudioLookup: ((String) -> URL?)? = nil

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var itemStatusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failedToEndObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var radioExtension: Task<Void, Error>? = nil
    private static let lowQueueThreshold = 5
    private var consecutiveFailures = 0
    private static let maxSkips = 3
    private var lastHandledEndItemID: ObjectIdentifier? = nil
    private var resolveTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var radioSeedTask: Task<Void, Never>?
    private static let logger = Logger(subsystem: "com.satriadinatar.ytmios", category: "JstMusic")

    private var artworkTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?

    private let artworkCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 20 * 1024 * 1024 // 20 MB cap for iPhone XR
        return cache
    }()

    private struct CachedStream {
        let stream: ResolvedAudioStream
        let fetchedAt: Date
    }

    private var prefetchedStreams: [String: CachedStream] = [:]
    private var prefetchedForTrackId: String? = nil

    private static let historyKey = "jstmusic_recent_plays"
    private var queueController = QueueController(
        recentlyPlayed: UserDefaults.standard.stringArray(forKey: AudioPlayerManager.historyKey) ?? []
    )
    private var smartTask: Task<Void, Never>?
    private var smartUnavailable = false
    private var activeStream: ResolvedAudioStream?
    private var expectedTrackDuration: Double = 0
    private var didAttemptStreamFallback = false
    private var currentArtwork: MPMediaItemArtwork?

    private(set) var isPlaying = false
    private(set) var isLoadingStream = false
    private(set) var isLoadingSmartShuffle = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var errorMessage: String? = nil

    // Radio tuner chips (from YouTube Music /next `subHeaderChipCloud`) & active station label
    private(set) var radioChips: [RadioChip] = []
    private(set) var activeRadioChipTitle: String? = nil
    private(set) var activeStationName: String? = nil

    // Lyrics state (loaded lazily when LyricsView is opened)
    private(set) var currentLyrics: LyricsDocument? = nil
    private(set) var currentLyricsTrackId: String? = nil
    private(set) var isLoadingLyrics = false
    var lyricsOffset: Double = 0

    // Like state (optimistic set synced with YouTube Music like/like & like/removelike)
    private(set) var likedTrackIds: Set<String> = []
    private(set) var isTogglingLike = false

    // Lightweight ambient accent color extracted once per track (zero GPU shader cost)
    private(set) var currentAccentColor: Color = Color(red: 0.10, green: 0.30, blue: 0.62)

    // Sleep timer
    private(set) var sleepTimerEndDate: Date? = nil

    var isCurrentTrackLiked: Bool {
        guard let id = currentTrack?.id else { return false }
        return likedTrackIds.contains(id)
    }

    func setSleepTimer(minutes: Int) {
        sleepTimerTask?.cancel()
        let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerEndDate = end
        Self.logger.info("Sleep timer set for \(minutes, privacy: .public) min")
        sleepTimerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled, let self else { return }
            self.player.pause()
            self.isPlaying = false
            self.sleepTimerEndDate = nil
            self.updateNowPlayingInfo()
            Self.logger.info("Sleep timer triggered pause")
        }
    }

    func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerEndDate = nil
    }

    var queueItems: [QueueItem] { queueController.items }
    var queue: [Track] { queueController.tracks }
    var currentIndex: Int? { queueController.currentIndex }
    var currentTrack: Track? { queueController.currentTrack }
    var shuffleMode: ShuffleMode { queueController.shuffleMode }
    var isShuffled: Bool { queueController.isShuffled }
    var isSmartShuffle: Bool { queueController.isSmartShuffle }
    var repeatMode: RepeatMode { queueController.repeatMode }

    /// Always true while a song is loaded: past the last one, Next continues with radio.
    var hasNext: Bool {
        currentTrack != nil
    }

    var hasPrevious: Bool {
        queueController.previousIndex() != nil || currentTime > 3.0
    }

    init(api: InnerTubeClient = InnerTubeClient()) {
        self.api = api
        let cacheDir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("LyricsCache", isDirectory: true)
        self.lyricsClient = LyricsClient(cacheDirectory: cacheDir)

        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .none
        configureAudioSession()
        configureRemoteCommands()
        observePlaybackTime()
        observeAudioNotifications()
    }

    func loadPreviewStateIfNeeded() -> String? {
        guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--ci-screen=") }) else {
            return nil
        }
        let screen = String(arg.dropFirst("--ci-screen=".count))
        let demoTracks = [
            Track(id: "demo-1", title: "Get Lucky", artist: "Daft Punk, Pharrell Williams", album: "Random Access Memories", durationSeconds: 248, isExplicit: false),
            Track(id: "demo-2", title: "Instant Crush", artist: "Daft Punk, Julian Casablancas", album: "Random Access Memories", durationSeconds: 337, isExplicit: false),
            Track(id: "demo-3", title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", durationSeconds: 200, isExplicit: false),
            Track(id: "demo-4", title: "Starboy", artist: "The Weeknd, Daft Punk", album: "Starboy", durationSeconds: 230, isExplicit: true),
            Track(id: "demo-5", title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming", durationSeconds: 243, isExplicit: false),
        ]
        queueController.setQueue(demoTracks, startingAt: "demo-1")
        currentTime = 64
        duration = 248
        isPlaying = true
        currentLyricsTrackId = "demo-1"
        currentLyrics = LRCParser.parse("""
        [00:45.00]Like the legend of the phoenix
        [00:52.00]All ends with beginnings
        [00:58.00]What keeps the planet spinning
        [01:02.00]The force from the beginning
        [01:10.00]We've come too far to give up who we are
        [01:18.00]So let's raise the bar and our cups to the stars
        [01:26.00]She's up all night 'til the sun
        [01:30.00]I'm up all night to get some
        """, source: "LRCLib")
        return screen
    }

    // MARK: - Queue Operations

    func play(track: Track, in tracks: [Track]) {
        radioSeedTask?.cancel()
        activeRadioChipTitle = nil
        activeStationName = nil
        cancelRadioExtension()
        consecutiveFailures = 0
        var list = tracks
        if !list.contains(where: { $0.id == track.id }) {
            list.insert(track, at: 0)
        }
        queueController.setQueue(list, startingAt: track.id)
        logQueue("play list")
        loadAndPlay(track: track)
    }

    /// Plays `track` immediately (zero-wait) and populates the queue with matching YouTube Music
    /// Radio tracks + tuner chips (*All*, *Familiar*, *Popular*, *Discover*, etc.) in the background.
    func playSongAndStartRadio(_ track: Track) {
        radioSeedTask?.cancel()
        activeRadioChipTitle = nil
        activeStationName = "Radio"
        cancelRadioExtension()
        consecutiveFailures = 0
        queueController.setQueue([track], startingAt: track.id)
        logQueue("start radio")
        loadAndPlay(track: track)

        let seedId = track.id
        radioSeedTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.api.fetchRadioPage(videoId: seedId, limit: 25)
                guard !Task.isCancelled,
                      self.queueController.tracks.first?.id == seedId
                else { return }

                self.radioChips = page.chips
                let existingIds = Set(self.queueController.tracks.map(\.id))
                for candidate in self.queueController.freshFirst(page.tracks) where !existingIds.contains(candidate.id) {
                    self.queueController.append(candidate, isRecommended: true)
                }
                self.logQueue("radio loaded fetched=\(page.tracks.count) chips=\(page.chips.count)")
                self.prefetchedForTrackId = nil
                self.updateNowPlayingInfo()
            } catch {
                // The selected song keeps playing; say why nothing follows it.
                guard !Task.isCancelled else { return }
                self.logFailure("radio load failed", error)
                self.errorMessage = "Could not load radio: \(error.localizedDescription)"
            }
        }
    }

    /// Retunes the current radio queue using a YouTube Music `RadioChip`
    /// (*All*, *Familiar*, *Popular*, *Discover*, *Deep cuts*, etc.).
    func applyRadioChip(_ chip: RadioChip) {
        guard let seed = currentTrack else { return }
        isLoadingSmartShuffle = true
        activeRadioChipTitle = chip.title
        activeStationName = chip.title
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingSmartShuffle = false }
            do {
                let page = try await self.api.fetchRadioPage(
                    videoId: seed.id,
                    playlistId: chip.playlistId,
                    params: chip.params,
                    limit: 30
                )
                if !page.chips.isEmpty {
                    self.radioChips = page.chips
                }
                var tracks = page.tracks
                // Some filters return only a handful of songs; fill up with the plain radio.
                if tracks.count < 10 {
                    let more = try await self.api.fetchRadioTracks(videoId: seed.id, limit: 25)
                    let known = Set(tracks.map(\.id))
                    tracks += more.filter { !known.contains($0.id) }
                }
                if !tracks.isEmpty {
                    self.cancelRadioExtension()
                    self.queueController.replaceUpcoming(
                        with: self.queueController.freshFirst(tracks),
                        isRecommended: true
                    )
                    self.prefetchedForTrackId = nil
                }
                self.logQueue("chip \(chip.title) fetched=\(page.tracks.count) used=\(tracks.count)")
            } catch {
                self.logFailure("chip failed", error)
                self.errorMessage = "Radio filter failed: \(error.localizedDescription)"
            }
        }
    }

    /// Loads YouTube Music Charts (Top 100 Indonesia `"ID"` or Global `"ZZ"`) as a playable radio station.
    func startChartsRadio(countryCode: String, label: String, shuffle: Bool = true) {
        isLoadingSmartShuffle = true
        activeRadioChipTitle = nil
        activeStationName = label
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingSmartShuffle = false }
            do {
                let charts = try await self.api.fetchCharts(countryCode: countryCode)
                var pool = charts.topSongs
                if pool.isEmpty, let firstPlaylist = charts.playlists.first, case .playlist(let id) = firstPlaylist.kind {
                    pool = try await self.api.fetchPlaylistTracks(browseId: id)
                }
                guard !pool.isEmpty else {
                    self.errorMessage = "No chart songs available right now."
                    return
                }
                self.cancelRadioExtension()
                let start = shuffle ? pool.randomElement() : pool.first
                self.queueController.setQueue(pool, startingAt: start?.id)
                if shuffle {
                    self.queueController.setShuffleMode(.smartSpread)
                }
                self.prefetchedForTrackId = nil
                if let first = self.queueController.currentTrack {
                    self.loadAndPlay(track: first)
                }
            } catch {
                self.errorMessage = "Charts failed: \(error.localizedDescription)"
            }
        }
    }

    /// Finds the user's personalized *My Supermix* (or first Mix playlist) on Home and launches it.
    func startSupermixRadio() {
        isLoadingSmartShuffle = true
        activeRadioChipTitle = nil
        activeStationName = "Supermix"
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingSmartShuffle = false }
            do {
                let home = try await self.api.fetchHomePage()
                let allCards = home.shelves.flatMap(\.items)
                let mixCard = allCards.first { card in
                    guard case .playlist = card.kind else { return false }
                    return card.title.localizedCaseInsensitiveContains("supermix")
                } ?? allCards.first { card in
                    guard case .playlist = card.kind else { return false }
                    return card.title.localizedCaseInsensitiveContains("mix")
                }

                guard let mixCard, case .playlist(let browseId) = mixCard.kind else {
                    // Fallback to Indonesia Top 100 when signed out / no Supermix found
                    self.startChartsRadio(countryCode: "ID", label: "Top 100 ID", shuffle: true)
                    return
                }

                var tracks = try await self.api.fetchPlaylistTracks(browseId: browseId)
                if tracks.isEmpty {
                    let page = try await self.api.fetchRadioPage(
                        videoId: self.currentTrack?.id ?? "",
                        playlistId: browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId,
                        limit: 30
                    )
                    tracks = page.tracks
                    if !page.chips.isEmpty { self.radioChips = page.chips }
                }
                guard !tracks.isEmpty else {
                    self.errorMessage = "Could not load Mix tracks."
                    return
                }
                let shuffled = DitheredShuffle.shuffle(tracks)
                self.activeStationName = mixCard.title
                self.cancelRadioExtension()
                self.queueController.setQueue(shuffled, startingAt: shuffled.first?.id)
                self.prefetchedForTrackId = nil
                if let first = self.queueController.currentTrack {
                    self.loadAndPlay(track: first)
                }
            } catch {
                self.errorMessage = "Supermix failed: \(error.localizedDescription)"
            }
        }
    }

    func playTrack(at index: Int) {
        guard let track = queueController.select(index: index) else { return }
        loadAndPlay(track: track)
        topUpRadioIfNeeded()
    }

    func playNextInQueue(_ track: Track) {
        let wasEmpty = queueController.tracks.isEmpty
        queueController.playNext(track)
        if wasEmpty {
            loadAndPlay(track: track)
        }
    }

    func appendToQueue(_ track: Track) {
        let wasEmpty = queueController.tracks.isEmpty
        queueController.append(track)
        if wasEmpty {
            loadAndPlay(track: track)
        }
    }

    func removeFromQueue(at offsets: IndexSet) {
        let removedCurrent = queueController.remove(atOffsets: offsets)
        prefetchedForTrackId = nil
        if removedCurrent {
            if let nextTrack = queueController.currentTrack {
                loadAndPlay(track: nextTrack)
            } else {
                player.pause()
                player.replaceCurrentItem(with: nil)
                isPlaying = false
                isLoadingStream = false
                currentTime = 0
                duration = 0
                updateNowPlayingInfo()
            }
        }
    }

    func moveQueueItems(from source: IndexSet, to destination: Int) {
        queueController.move(fromOffsets: source, toOffset: destination)
        prefetchedForTrackId = nil
    }

    func playNext(manual: Bool = true) {
        guard let nextIdx = queueController.nextIndex(manual: manual),
              let track = queueController.select(index: nextIdx)
        else {
            continueWithRadio(manual: manual)
            return
        }
        logQueue("next manual=\(manual)")
        loadAndPlay(track: track)
        topUpRadioIfNeeded()
    }

    /// Runs when the queue is out of songs, whether the last one ended or Next was pressed:
    /// appends the current song's radio and moves on.
    private func continueWithRadio(manual: Bool) {
        guard let seed = currentTrack else {
            isPlaying = false
            updateNowPlayingInfo()
            return
        }

        logQueue("end of queue manual=\(manual)")
        beginTransitionBackgroundTask()
        let request = extendQueueWithRadio(seed: seed)
        Task { [weak self] in
            do {
                try await request.value
                // Another song was picked while the radio was loading.
                guard let self, self.currentTrack?.id == seed.id else { return }
                guard self.queueController.nextIndex(manual: manual) != nil else {
                    self.stopAtEndOfQueue(manual: manual, reason: "No more songs found for this radio.")
                    return
                }
                self.playNext(manual: manual)
            } catch is CancellationError {
                // A new queue replaced this one.
            } catch {
                self?.stopAtEndOfQueue(manual: manual, reason: "Could not load more songs: \(error.localizedDescription)")
            }
        }
    }

    /// Appends the radio of `seed` to the queue. Callers arriving while a request is in
    /// flight share it.
    private func extendQueueWithRadio(seed: Track) -> Task<Void, Error> {
        if let radioExtension { return radioExtension }
        let task = Task { [weak self] in
            guard let self else { return }
            // A cancelled request must not clear the one that replaced it.
            defer { if !Task.isCancelled { self.radioExtension = nil } }
            let radio = try await self.api.fetchRadioTracks(videoId: seed.id, limit: 25)
            try Task.checkCancellation()
            let existingIds = Set(self.queueController.tracks.map(\.id))
            for track in self.queueController.freshFirst(radio) where !existingIds.contains(track.id) {
                self.queueController.append(track, isRecommended: true)
            }
            self.logQueue("radio extended fetched=\(radio.count)")
        }
        radioExtension = task
        return task
    }

    /// Keeps a radio station endless.
    private func topUpRadioIfNeeded() {
        guard activeStationName != nil,
              queueController.unplayedCount < Self.lowQueueThreshold,
              let seed = currentTrack
        else { return }
        let request = extendQueueWithRadio(seed: seed)
        Task { [weak self] in
            do {
                try await request.value
            } catch is CancellationError {
                // A new queue replaced this one.
            } catch {
                self?.errorMessage = "Could not load more songs: \(error.localizedDescription)"
            }
        }
    }

    private func cancelRadioExtension() {
        radioExtension?.cancel()
        radioExtension = nil
        cancelSmartShuffle()
        smartUnavailable = false
    }

    private func stopAtEndOfQueue(manual: Bool, reason: String) {
        errorMessage = reason
        logQueue("stopped at end of queue manual=\(manual)")
        // After a manual Next the current song is still playing.
        if !manual {
            isPlaying = false
        }
        endTransitionBackgroundTask()
        updateNowPlayingInfo()
    }

    /// Deals a new order for the songs still to come.
    func reshuffleUpcoming() {
        queueController.reshuffleUpcoming()
        prefetchedForTrackId = nil
        logQueue("reshuffle")
    }

    func playPrevious() {
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard let prevIdx = queueController.previousIndex(),
              let track = queueController.select(index: prevIdx)
        else {
            seek(to: 0)
            return
        }
        loadAndPlay(track: track)
    }

    func toggleShuffle() {
        queueController.toggleShuffle()
        prefetchedForTrackId = nil
        logQueue("shuffle changed")
    }

    /// The single transport button: Off, then Shuffle, then Smart Shuffle.
    func cycleShuffle() {
        if smartTask != nil || isSmartShuffle || (isShuffled && smartUnavailable) {
            setShuffleMode(.off)
        } else if !isShuffled {
            smartUnavailable = false
            setShuffleMode(.smartSpread)
        } else {
            enableSmartShuffle()
        }
    }

    func setShuffleMode(_ mode: ShuffleMode) {
        if mode == .off {
            cancelSmartShuffle()
            queueController.removeSmartShuffleTracks()
        }
        queueController.setShuffleMode(mode)
        prefetchedForTrackId = nil
        logQueue("shuffle changed")
    }

    func enableSmartShuffle() {
        if queueController.isSmartShuffle {
            queueController.removeSmartShuffleTracks()
            activeRadioChipTitle = nil
            prefetchedForTrackId = nil
            return
        }
        guard let seed = currentTrack, smartTask == nil else { return }
        isLoadingSmartShuffle = true
        errorMessage = nil
        smartTask = Task { [weak self] in
            guard let self else { return }
            // A cancelled request must not clear the one that replaced it.
            defer {
                if !Task.isCancelled {
                    self.smartTask = nil
                    self.isLoadingSmartShuffle = false
                }
            }
            do {
                let page = try await self.api.fetchRadioPage(videoId: seed.id, limit: 50)
                try Task.checkCancellation()
                if !page.chips.isEmpty {
                    self.radioChips = page.chips
                }
                if !self.queueController.isShuffled {
                    self.queueController.setShuffleMode(.smartSpread)
                }
                self.queueController.applySmartShuffle(
                    recommendations: self.queueController.freshFirst(page.tracks),
                    interval: 3
                )
                if self.queueController.isSmartShuffle {
                    self.activeStationName = "Smart Mix"
                } else {
                    self.smartUnavailable = true
                    self.errorMessage = "No new songs to suggest right now."
                }
                self.prefetchedForTrackId = nil
                self.logQueue("smart shuffle fetched=\(page.tracks.count)")
            } catch is CancellationError {
                // Shuffle was switched off or the queue was replaced.
            } catch {
                guard !Task.isCancelled else { return }
                self.smartUnavailable = true
                self.logFailure("smart shuffle failed", error)
                self.errorMessage = "Smart Shuffle failed: \(error.localizedDescription)"
            }
        }
    }

    private func cancelSmartShuffle() {
        guard let smartTask else { return }
        smartTask.cancel()
        self.smartTask = nil
        isLoadingSmartShuffle = false
    }

    func cycleRepeatMode() {
        queueController.cycleRepeatMode()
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

    // MARK: - Lazy Synced Lyrics

    func loadLyricsForCurrentTrack() {
        guard let track = currentTrack else {
            currentLyrics = nil
            currentLyricsTrackId = nil
            return
        }
        if currentLyricsTrackId == track.id && (currentLyrics != nil || isLoadingLyrics) {
            return
        }

        lyricsTask?.cancel()
        currentLyrics = nil
        currentLyricsTrackId = track.id
        lyricsOffset = 0
        isLoadingLyrics = true

        lyricsTask = Task { [weak self] in
            guard let self else { return }
            var doc = await self.lyricsClient.fetchLyrics(for: track)
            if doc == nil, !Task.isCancelled {
                if let ytDoc = await self.api.fetchYouTubeLyrics(videoId: track.id) {
                    await self.lyricsClient.cacheDocument(ytDoc, videoId: track.id)
                    doc = ytDoc
                }
            }
            guard !Task.isCancelled, self.currentTrack?.id == track.id else { return }
            self.currentLyrics = doc
            self.isLoadingLyrics = false
        }
    }

    // MARK: - Stream Resolution, Prefetch & Playback

    private func loadAndPlay(track: Track) {
        resolveTask?.cancel()
        artworkTask?.cancel()
        itemStatusObserver = nil
        lastHandledEndItemID = nil

        // Keep app awake while resolving & buffering the next track in background (TWS / locked screen)
        beginTransitionBackgroundTask()
        ensureAudioSessionActive()

        queueController.recordPlayed(track.id)
        UserDefaults.standard.set(queueController.recentlyPlayed, forKey: Self.historyKey)

        errorMessage = nil
        isLoadingStream = true
        currentTime = 0
        expectedTrackDuration = track.durationSeconds
        duration = track.durationSeconds
        activeStream = nil
        didAttemptStreamFallback = false
        currentArtwork = nil
        prefetchedForTrackId = nil

        if currentLyricsTrackId != track.id {
            currentLyrics = nil
            currentLyricsTrackId = nil
            isLoadingLyrics = false
            lyricsOffset = 0
        }

        updateNowPlayingInfo()
        loadArtworkForLockScreen(url: track.artworkURL, trackId: track.id)

        // 1. Offline-first: play local cached `.m4a` instantaneously with zero network usage
        if let localURL = offlineAudioLookup?(track.id) {
            Self.logger.info("Playing offline cached track \(track.id, privacy: .public)")
            startPlayback(url: localURL, userAgent: InnerTubeClient.webUserAgent)
            return
        }

        // 2. Use fresh prefetched stream immediately when available
        if let cached = prefetchedStreams[track.id],
           Date().timeIntervalSince(cached.fetchedAt) < 20 * 60 {
            playResolvedStream(cached.stream)
            return
        }

        resolveTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = try await self.api.resolveAudioStream(videoId: track.id)
                guard !Task.isCancelled else { return }

                self.prefetchedStreams[track.id] = CachedStream(stream: stream, fetchedAt: Date())
                self.playResolvedStream(stream)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.skipUnplayableTrack(error: error)
            }
        }
    }

    /// Resolves the next two streams early, so Next does not wait on a slow connection.
    private func prefetchUpcomingIfNeeded() {
        guard let current = currentTrack,
              prefetchedForTrackId != current.id,
              currentTime >= 3
        else { return }

        prefetchedForTrackId = current.id
        let wanted = queueController.upcomingTracks(2).filter { track in
            if track.id == current.id || offlineAudioLookup?(track.id) != nil { return false }
            guard let cached = prefetchedStreams[track.id] else { return true }
            return Date().timeIntervalSince(cached.fetchedAt) >= 15 * 60
        }

        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            for track in wanted {
                guard let self, !Task.isCancelled else { return }
                do {
                    let stream = try await self.api.resolveAudioStream(videoId: track.id)
                    self.prefetchedStreams[track.id] = CachedStream(stream: stream, fetchedAt: Date())
                } catch {
                    // Not fatal: the song is resolved again when its turn comes.
                    if !Task.isCancelled { self.logFailure("prefetch failed", error) }
                }
            }
        }
    }

    /// Prefers audio-only HLS (`itag 234`) on iOS AVPlayer to avoid YouTube's fMP4 `itag 140` 2x duration bug,
    /// falling back to `primaryURL` if HLS is unavailable or fails.
    private func playResolvedStream(_ stream: ResolvedAudioStream) {
        activeStream = stream
        if stream.durationSeconds > 0 {
            expectedTrackDuration = stream.durationSeconds
            duration = stream.durationSeconds
        }
        let playbackURL = stream.hlsFallbackURL ?? stream.primaryURL
        startPlayback(url: playbackURL, userAgent: stream.userAgent)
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
                    self.consecutiveFailures = 0
                    self.isLoadingStream = false
                    let itemSeconds = observedItem.duration.seconds
                    if itemSeconds.isFinite && itemSeconds > 0 {
                        // Guard against iOS AVPlayer reporting 2x duration on YouTube fragmented MP4 (itag 140)
                        if self.expectedTrackDuration <= 0 || abs(itemSeconds - self.expectedTrackDuration) <= max(self.expectedTrackDuration * 0.15, 10) {
                            self.duration = itemSeconds
                        } else {
                            Self.logger.notice("Ignoring anomalous AVPlayerItem duration \(itemSeconds, privacy: .public)s (expected \(self.expectedTrackDuration, privacy: .public)s)")
                            self.duration = self.expectedTrackDuration
                        }
                    }
                    if self.isPlaying && self.player.rate == 0 {
                        self.player.play()
                    }
                    self.endTransitionBackgroundTask()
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
        if !didAttemptStreamFallback, let stream = activeStream {
            didAttemptStreamFallback = true
            // If HLS failed, fall back to progressive AAC primaryURL; if primaryURL failed, fall back to HLS
            let alternateURL = (stream.hlsFallbackURL != nil) ? stream.primaryURL : nil
            if let alternateURL {
                startPlayback(url: alternateURL, userAgent: stream.userAgent)
                return
            }
        }

        skipUnplayableTrack(error: error)
    }

    /// A song that will not load must not stop the station. Gives up after a few in a row,
    /// or at once when the phone is offline.
    private func skipUnplayableTrack(error: Error?) {
        logFailure("playback failed", error)
        consecutiveFailures += 1
        let isOffline = (error as? URLError)?.code == .notConnectedToInternet

        if !isOffline, consecutiveFailures <= Self.maxSkips, repeatMode != .one {
            playNext(manual: false)
            errorMessage = "Skipped a song that could not be played."
            return
        }

        isLoadingStream = false
        isPlaying = false
        errorMessage = error?.localizedDescription ?? "Playback failed."
        endTransitionBackgroundTask()
        updateNowPlayingInfo()
    }

    /// Queue state for debugging over USB (`scripts/ios-logs.sh`). Counts and modes only:
    /// no titles, search text, or account data.
    private func logQueue(_ event: String) {
        let summary = "\(event) | size=\(queueController.items.count) index=\(queueController.currentIndex ?? -1) "
            + "unplayed=\(queueController.unplayedCount) shuffle=\(queueController.shuffleMode.rawValue) "
            + "station=\(activeStationName != nil)"
        Self.logger.notice("\(summary, privacy: .public)")
    }

    /// Logs only the error's domain and code, since descriptions can carry URLs.
    private func logFailure(_ event: String, _ error: Error?) {
        let domain = (error as NSError?)?.domain ?? "none"
        let code = (error as NSError?)?.code ?? 0
        Self.logger.error("\(event, privacy: .public) | domain=\(domain, privacy: .public) code=\(code, privacy: .public)")
    }

    private func beginTransitionBackgroundTask() {
        endTransitionBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "JstMusicTrackTransition") { [weak self] in
            Task { @MainActor in
                self?.endTransitionBackgroundTask()
            }
        }
    }

    private func endTransitionBackgroundTask() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    private func ensureAudioSessionActive() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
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
                self?.playNext(manual: true)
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

        commandCenter.likeCommand.isEnabled = true
        commandCenter.likeCommand.localizedTitle = "Like"
        commandCenter.likeCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.toggleLikeCurrentTrack()
            }
            return .success
        }
    }

    func toggleLikeCurrentTrack() {
        guard let track = currentTrack, !isTogglingLike else { return }
        let targetLiked = !likedTrackIds.contains(track.id)

        if targetLiked {
            likedTrackIds.insert(track.id)
        } else {
            likedTrackIds.remove(track.id)
        }
        MPRemoteCommandCenter.shared().likeCommand.isActive = targetLiked
        isTogglingLike = true
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.setLikeStatus(videoId: track.id, liked: targetLiked)
            } catch {
                // Revert optimistic toggle if signed out or network failed
                if targetLiked {
                    self.likedTrackIds.remove(track.id)
                } else {
                    self.likedTrackIds.insert(track.id)
                }
                MPRemoteCommandCenter.shared().likeCommand.isActive = self.isCurrentTrackLiked
                self.errorMessage = error.localizedDescription
            }
            self.isTogglingLike = false
        }
    }

    private func observePlaybackTime() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                if time.seconds.isFinite {
                    self.currentTime = time.seconds
                    self.prefetchUpcomingIfNeeded()

                    // Safety net: advance cleanly at the real song end even if fMP4 container reports 2x duration
                    if self.isPlaying,
                       !self.isLoadingStream,
                       self.duration > 5,
                       time.seconds >= self.duration - 0.15,
                       let item = self.player.currentItem {
                        self.handleTrackDidFinish(finishedItem: item)
                    }
                }
            }
        }
    }

    private func handleTrackDidFinish(finishedItem: AVPlayerItem) {
        let itemID = ObjectIdentifier(finishedItem)
        guard lastHandledEndItemID != itemID else { return }
        lastHandledEndItemID = itemID

        Self.logger.info("Track finished, advancing queue (repeat=\(self.repeatMode.rawValue, privacy: .public))")

        if repeatMode == .one {
            lastHandledEndItemID = nil
            seek(to: 0)
            player.play()
            isPlaying = true
            updateNowPlayingInfo()
            return
        }

        playNext(manual: false)
    }

    private func observeAudioNotifications() {
        let center = NotificationCenter.default

        endObserver = center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self,
                      let finishedItem = notification.object as? AVPlayerItem,
                      finishedItem === self.player.currentItem
                else { return }
                self.handleTrackDidFinish(finishedItem: finishedItem)
            }
        }

        failedToEndObserver = center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self,
                      let failedItem = notification.object as? AVPlayerItem,
                      failedItem === self.player.currentItem
                else { return }

                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Self.logger.error("AVPlayerItemFailedToPlayToEndTime: \(error?.localizedDescription ?? "unknown", privacy: .public)")

                // If stream cut off right near the end (> 92% played), advance cleanly to next track
                if self.duration > 10 && self.currentTime >= self.duration * 0.92 {
                    self.handleTrackDidFinish(finishedItem: failedItem)
                } else {
                    self.handlePlaybackFailure(error: error)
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
        guard let url else {
            currentAccentColor = Color(red: 0.10, green: 0.30, blue: 0.62)
            return
        }

        if let cached = artworkCache.object(forKey: url as NSURL) {
            currentArtwork = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            currentAccentColor = Self.extractAmbientColor(from: cached)
            updateNowPlayingInfo()
            return
        }

        artworkTask = Task { [weak self] in
            guard let self else { return }
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled,
                  let image = UIImage(data: data)
            else { return }

            self.artworkCache.setObject(image, forKey: url as NSURL, cost: data.count)
            guard self.currentTrack?.id == trackId else { return }
            self.currentArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.currentAccentColor = Self.extractAmbientColor(from: image)
            self.updateNowPlayingInfo()
        }
    }

    /// Downsamples `image` to a 1x1 pixel in CPU memory (< 0.05ms) to derive a rich dark ambient tint.
    private static func extractAmbientColor(from image: UIImage) -> Color {
        guard let cgImage = image.cgImage else {
            return Color(red: 0.48, green: 0.11, blue: 0.19)
        }
        var pixel: [UInt8] = [0, 0, 0, 0]
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Color(red: 0.48, green: 0.11, blue: 0.19)
        }
        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        let r = Double(pixel[0]) / 255.0
        let g = Double(pixel[1]) / 255.0
        let b = Double(pixel[2]) / 255.0
        // Keep backdrop rich & legible under white text
        let clamp = { (v: Double) in min(max(v * 0.85, 0.10), 0.62) }
        return Color(red: clamp(r), green: clamp(g), blue: clamp(b))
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
