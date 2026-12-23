import Foundation
import Observation
import YTMCore

/// Manages streaming `.m4a` audio downloads + synced lyrics prefetch into `OfflineStore`
/// so tracks play instantaneously offline (airplane mode / MRT / tunnel) with zero RAM spike.
@MainActor
@Observable
final class DownloadManager {
    private let api: InnerTubeClient
    private let lyricsClient: LyricsClient
    private let store: OfflineStore

    private(set) var downloadedTracks: [OfflineTrackMetadata] = []
    private(set) var downloadingIds: Set<String> = []
    private(set) var errorMessage: String? = nil

    var totalSizeFormatted: String {
        OfflineStore.formatByteCount(store.totalBytes())
    }

    init(api: InnerTubeClient, lyricsClient: LyricsClient) {
        self.api = api
        self.lyricsClient = lyricsClient
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("OfflineMusic", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("OfflineMusic", isDirectory: true)
        self.store = OfflineStore(directoryURL: dir)
        self.downloadedTracks = store.allTracks()
    }

    func isDownloaded(_ videoId: String) -> Bool {
        downloadedTracks.contains { $0.track.id == videoId }
    }

    func isDownloading(_ videoId: String) -> Bool {
        downloadingIds.contains(videoId)
    }

    func localAudioURL(for videoId: String) -> URL? {
        store.localAudioURL(for: videoId)
    }

    func download(track: Track) {
        guard !isDownloaded(track.id), !isDownloading(track.id) else { return }
        downloadingIds.insert(track.id)
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.downloadingIds.remove(track.id) }

            do {
                let stream = try await self.api.resolveAudioStream(videoId: track.id)
                guard !stream.isHLS else {
                    self.errorMessage = "Only direct AAC tracks can be downloaded for offline playback."
                    return
                }

                var request = URLRequest(url: stream.primaryURL)
                request.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
                // YouTube resets the connection for a media request without a range.
                request.setValue("bytes=0-", forHTTPHeaderField: "Range")
                request.timeoutInterval = 120

                // Stream directly to disk so memory stays flat on iPhone XR / 15
                let (tempURL, response) = try await URLSession.shared.download(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw InnerTubeError.httpStatus(http.statusCode, "Audio download failed.")
                }

                // Offline playback needs a known duration to reject AVPlayer's doubled one.
                let saved = track.durationSeconds > 0 ? track : Track(
                    id: track.id,
                    title: track.title,
                    artist: track.artist,
                    album: track.album,
                    durationSeconds: stream.durationSeconds,
                    artworkURL: track.artworkURL,
                    isExplicit: track.isExplicit
                )
                _ = try self.store.moveDownloadedAudio(from: tempURL, for: saved)
                self.downloadedTracks = self.store.allTracks()

                // Also prefetch & cache synced lyrics so lyrics work offline too
                if await self.lyricsClient.fetchLyrics(for: track) == nil {
                    if let ytLyrics = await self.api.fetchYouTubeLyrics(videoId: track.id) {
                        await self.lyricsClient.cacheDocument(ytLyrics, videoId: track.id)
                    }
                }
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func remove(videoId: String) {
        do {
            try store.remove(videoId: videoId)
            downloadedTracks = store.allTracks()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeAll() {
        do {
            try store.removeAll()
            downloadedTracks = []
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
