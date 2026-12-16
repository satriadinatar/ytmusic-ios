import SwiftUI
import YTMCore

struct NowPlayingSheet: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0
    @State private var showQueue = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                if let track = player.currentTrack {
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
                    .frame(width: 280, height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 8)

                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Text(track.title)
                                .font(.title3.weight(.bold))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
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
                    .padding(.horizontal)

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
                    HStack(spacing: 42) {
                        Button {
                            player.playPrevious()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.title)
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
                                    .font(.system(size: 62))
                            }
                        }

                        Button {
                            player.playNext()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.title)
                        }
                        .disabled(!player.hasNext)
                    }
                    .foregroundStyle(.primary)

                    if let error = player.errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }

                    HStack(spacing: 28) {
                        Button {
                            player.shuffleQueue()
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .font(.subheadline)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            showQueue = true
                        } label: {
                            Label("Queue (\(player.queue.count))", systemImage: "list.bullet")
                                .font(.subheadline)
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer(minLength: 8)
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
                    }
                    .navigationTitle("Up Next")
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Close") { showQueue = false }
                        }
                    }
                }
            }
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
