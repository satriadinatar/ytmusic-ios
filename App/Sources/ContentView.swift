import SwiftUI
import YTMCore

struct ContentView: View {
    @Environment(AudioPlayerManager.self) private var player

    @State private var searchQuery = ""
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var searchError: String? = nil
    @State private var showNowPlaying = false
    @State private var startSheetWithLyrics = false

    var body: some View {
        NavigationStack {
            Group {
                if isSearching && results.isEmpty {
                    ProgressView("Searching YouTube Music...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if results.isEmpty {
                    ContentUnavailableView {
                        Label("Search YouTube Music", systemImage: "magnifyingglass")
                    } description: {
                        Text("Find songs to play with hardware-decoded AAC/HLS audio and background commute controls.")
                    }
                } else {
                    List {
                        if let error = searchError ?? player.errorMessage {
                            Section {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }

                        Section("Songs") {
                            ForEach(results) { track in
                                Button {
                                    player.play(track: track, in: results)
                                } label: {
                                    TrackRow(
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
                                }
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        player.playNextInQueue(track)
                                    } label: {
                                        Label("Play Next", systemImage: "text.insert")
                                    }
                                    .tint(.indigo)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("YTM")
            .searchable(text: $searchQuery, prompt: "Songs, artists, albums")
            .onSubmit(of: .search) {
                Task { await performSearch() }
            }
            .toolbar {
                if !player.queue.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            player.toggleShuffle()
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                MiniPlayerBar {
                    startSheetWithLyrics = false
                    showNowPlaying = true
                }
            }
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingSheet(initialShowLyrics: startSheetWithLyrics)
            }
            .onAppear {
                if let screen = player.loadPreviewStateIfNeeded() {
                    results = player.queue
                    searchQuery = "Daft Punk"
                    if screen == "nowplaying" {
                        startSheetWithLyrics = false
                        showNowPlaying = true
                    } else if screen == "lyrics" {
                        startSheetWithLyrics = true
                        showNowPlaying = true
                    }
                }
            }
        }
    }

    private func performSearch() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        isSearching = true
        searchError = nil
        do {
            let page = try await player.api.searchSongs(query: query)
            results = page.tracks
        } catch {
            searchError = error.localizedDescription
        }
        isSearching = false
    }
}

private struct TrackRow: View {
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
                        .foregroundStyle(isCurrent ? .red : .primary)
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
                    .foregroundStyle(.red)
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
