import SwiftUI
import YTMCore

/// Reusable track row used across Search, Home Quick Picks, and Playlist/Album detail screens.
struct TrackListRow: View {
    let track: Track
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: track.artworkURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                default:
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.2))
                        .overlay {
                            Image(systemName: "music.note")
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(track.title)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.blue : Color.primary)
                        .lineLimit(1)
                    if track.isExplicit {
                        Text("E")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.25), in: RoundedRectangle(cornerRadius: 3))
                    }
                }

                Text(track.album.map { "\(track.artist) • \($0)" } ?? track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isCurrent {
                Image(systemName: "waveform")
                    .foregroundStyle(.blue)
            } else if track.durationSeconds > 0 {
                Text(formatDuration(track.durationSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Destination screen for Liked Songs, Listening History, Playlists, and Albums.
struct PlaylistDetailView: View {
    enum Source: Hashable {
        case likedSongs
        case history
        case browse(browseId: String, title: String, subtitle: String, artworkURL: URL?)

        var title: String {
            switch self {
            case .likedSongs: return "Liked Songs"
            case .history: return "History"
            case .browse(_, let title, _, _): return title
            }
        }

        var subtitle: String {
            switch self {
            case .likedSongs: return "Your liked tracks on YouTube Music"
            case .history: return "Recently played tracks"
            case .browse(_, _, let subtitle, _): return subtitle
            }
        }

        var artworkURL: URL? {
            if case .browse(_, _, _, let url) = self { return url }
            return nil
        }
    }

    @Environment(AudioPlayerManager.self) private var player
    @Environment(DownloadManager.self) private var downloads

    let source: Source

    @State private var tracks: [Track] = []
    @State private var isLoading = false
    @State private var errorMessage: String? = nil

    var body: some View {
        Group {
            if isLoading && tracks.isEmpty {
                ProgressView("Loading tracks...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = errorMessage, tracks.isEmpty {
                ContentUnavailableView {
                    Label("Unable to Load", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") {
                        Task { await loadTracks() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            } else if tracks.isEmpty {
                ContentUnavailableView(
                    "No Tracks",
                    systemImage: "music.note.list",
                    description: Text("No songs were found in this collection.")
                )
            } else {
                List {
                    Section {
                        headerView
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    Section("\(tracks.count) Songs") {
                        ForEach(tracks) { track in
                            Button {
                                player.play(track: track, in: tracks)
                            } label: {
                                TrackListRow(
                                    track: track,
                                    isCurrent: player.currentTrack?.id == track.id
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    player.playNextInQueue(track)
                                } label: {
                                    Label("Play Next", systemImage: "text.insert")
                                }
                                Button {
                                    player.appendToQueue(track)
                                } label: {
                                    Label("Add to Queue", systemImage: "text.append")
                                }
                                if downloads.isDownloaded(track.id) {
                                    Button(role: .destructive) {
                                        downloads.remove(videoId: track.id)
                                    } label: {
                                        Label("Remove Download", systemImage: "trash")
                                    }
                                } else {
                                    Button {
                                        downloads.download(track: track)
                                    } label: {
                                        Label("Download for Offline", systemImage: "arrow.down.circle")
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
            }
        }
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: source) {
            await loadTracks()
        }
        .refreshable {
            await loadTracks()
        }
    }

    private var headerView: some View {
        VStack(spacing: 12) {
            if let url = source.artworkURL ?? tracks.first?.artworkURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        placeholderArtwork
                    }
                }
                .frame(width: 160, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
            } else {
                placeholderArtwork
                    .frame(width: 160, height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            VStack(spacing: 4) {
                Text(source.title)
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                if !source.subtitle.isEmpty {
                    Text(source.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            HStack(spacing: 12) {
                Button {
                    if let first = tracks.first {
                        player.play(track: first, in: tracks)
                    }
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)

                Button {
                    if let pick = tracks.randomElement() {
                        player.play(track: pick, in: tracks)
                        if !player.isShuffled {
                            player.toggleShuffle()
                        }
                    }
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var placeholderArtwork: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.red.opacity(0.18))
            .overlay {
                Image(systemName: source == .likedSongs ? "heart.fill" : (source == .history ? "clock.fill" : "music.note.list"))
                    .font(.system(size: 46))
                    .foregroundStyle(.red)
            }
    }

    private func loadTracks() async {
        isLoading = true
        errorMessage = nil
        do {
            switch source {
            case .likedSongs:
                tracks = try await player.api.fetchLikedSongs()
            case .history:
                tracks = try await player.api.fetchHistory()
            case .browse(let browseId, _, _, _):
                tracks = try await player.api.fetchPlaylistTracks(browseId: browseId)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
