import SwiftUI
import YTMCore

/// Offline Downloads screen — plays cached `.m4a` + `.lrc` tracks with zero internet connection.
struct DownloadsView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(DownloadManager.self) private var downloads

    @State private var showClearConfirm = false

    private var tracks: [Track] {
        downloads.downloadedTracks.map(\.track)
    }

    var body: some View {
        Group {
            if downloads.downloadedTracks.isEmpty {
                ContentUnavailableView {
                    Label("No Downloads Yet", systemImage: "arrow.down.circle")
                } description: {
                    Text("Tap the download icon in Now Playing or long-press any song to save `.m4a` audio and lyrics for offline listening.")
                }
            } else {
                List {
                    Section {
                        VStack(spacing: 10) {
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

                            Text("\(downloads.downloadedTracks.count) songs • \(downloads.totalSizeFormatted) stored locally")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    if let error = downloads.errorMessage {
                        Section {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }

                    Section("Offline Tracks") {
                        ForEach(downloads.downloadedTracks) { item in
                            Button {
                                player.play(track: item.track, in: tracks)
                            } label: {
                                HStack(spacing: 10) {
                                    TrackListRow(
                                        track: item.track,
                                        isCurrent: player.currentTrack?.id == item.track.id
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    downloads.remove(videoId: item.track.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button {
                                    player.playNextInQueue(item.track)
                                } label: {
                                    Label("Play Next", systemImage: "text.insert")
                                }
                                Button(role: .destructive) {
                                    downloads.remove(videoId: item.track.id)
                                } label: {
                                    Label("Remove Download", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !downloads.downloadedTracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            }
        }
        .confirmationDialog("Remove all downloaded songs?", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("Remove All (\(downloads.totalSizeFormatted))", role: .destructive) {
                downloads.removeAll()
            }
        }
    }
}
