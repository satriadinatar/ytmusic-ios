import SwiftUI
import YTMCore

struct NowPlayingSheet: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0
    @State private var showQueue = false
    @State private var showLyrics: Bool

    init(initialShowLyrics: Bool = false) {
        _showLyrics = State(initialValue: initialShowLyrics)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let track = player.currentTrack {
                    if showLyrics {
                        LyricsView()
                            .frame(maxHeight: 330)
                    } else {
                        Spacer(minLength: 4)

                        AsyncImage(url: track.artworkURL) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            default:
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color.secondary.opacity(0.2))
                                    .overlay {
                                        Image(systemName: "music.note")
                                            .font(.system(size: 52))
                                            .foregroundStyle(.secondary)
                                    }
                            }
                        }
                        .frame(width: 260, height: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                    }

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(track.title)
                                    .font(.title3.weight(.bold))
                                    .lineLimit(2)
                                if track.isExplicit {
                                    Text("E")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
                                }
                            }

                            Text(track.album.map { "\(track.artist) • \($0)" } ?? track.artist)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Button {
                            player.toggleLikeCurrentTrack()
                        } label: {
                            Image(systemName: player.isCurrentTrackLiked ? "heart.fill" : "heart")
                                .font(.title2)
                                .foregroundStyle(player.isCurrentTrackLiked ? Color.red : Color.secondary)
                        }
                        .disabled(player.isTogglingLike)
                        .accessibilityLabel(player.isCurrentTrackLiked ? "Unlike song" : "Like song")
                    }
                    .padding(.horizontal, 24)

                    // Scrubber
                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { isScrubbing ? scrubTime : player.currentTime },
                                set: { scrubTime = $0 }
                            ),
                            in: 0...max(player.duration, 1)
                        ) { editing in
                            isScrubbing = editing
                            if !editing {
                                player.seek(to: scrubTime)
                            }
                        }
                        .tint(.white)

                        HStack {
                            Text(formatTime(isScrubbing ? scrubTime : player.currentTime))
                            Spacer()
                            Text(formatTime(player.duration))
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 24)

                    // Transport controls
                    HStack(spacing: 30) {
                        Button {
                            player.toggleShuffle()
                        } label: {
                            Image(systemName: "shuffle")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(player.isShuffled ? Color.red : Color.secondary)
                        }

                        Button {
                            player.playPrevious()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.title2)
                        }
                        .disabled(!player.hasPrevious)

                        Button {
                            player.togglePlayPause()
                        } label: {
                            if player.isLoadingStream {
                                ProgressView()
                                    .controlSize(.large)
                                    .frame(width: 56, height: 56)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 60))
                            }
                        }

                        Button {
                            player.playNext(manual: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.title2)
                        }
                        .disabled(!player.hasNext)

                        Button {
                            player.cycleRepeatMode()
                        } label: {
                            Image(systemName: repeatIcon)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(player.repeatMode == .off ? Color.secondary : Color.red)
                        }
                    }
                    .foregroundStyle(.primary)

                    if let error = player.errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }

                    // Bottom action pills
                    HStack(spacing: 12) {
                        Button {
                            showLyrics.toggle()
                        } label: {
                            Label("Lyrics", systemImage: "quote.bubble")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(showLyrics ? Color.red : Color.secondary)

                        Button {
                            player.enableSmartShuffle()
                        } label: {
                            if player.isLoadingSmartShuffle {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Label("Smart", systemImage: "sparkles")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(player.isSmartShuffle ? Color.red : Color.secondary)

                        Button {
                            showQueue = true
                        } label: {
                            Label("Queue (\(player.queue.count))", systemImage: "list.bullet")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer(minLength: 4)
                } else {
                    ContentUnavailableView("Nothing Playing", systemImage: "music.note")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showQueue) {
                NavigationStack {
                    List {
                        ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, item in
                            Button {
                                player.playTrack(at: index)
                                showQueue = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.body.weight(player.currentIndex == index ? .bold : .regular))
                                            .foregroundStyle(player.currentIndex == index ? .red : .primary)
                                            .lineLimit(1)
                                        Text(item.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if player.currentIndex == index {
                                        Image(systemName: "waveform")
                                            .foregroundStyle(.red)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            player.removeFromQueue(at: offsets)
                        }
                        .onMove { source, destination in
                            player.moveQueueItems(from: source, to: destination)
                        }
                    }
                    .navigationTitle("Up Next")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            EditButton()
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Close") { showQueue = false }
                        }
                    }
                }
            }
        }
    }

    private var repeatIcon: String {
        switch player.repeatMode {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
