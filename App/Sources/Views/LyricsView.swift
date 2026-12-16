import SwiftUI
import YTMCore

struct LyricsView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if player.isLoadingLyrics {
                ProgressView("Loading lyrics...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let doc = player.currentLyrics, !doc.lines.isEmpty {
                let activeIndex = doc.activeLineIndex(at: player.currentTime, offset: player.lyricsOffset)

                VStack(spacing: 8) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                ForEach(doc.lines) { line in
                                    let isActive = doc.isSynced && activeIndex == line.id
                                    Text(line.text.isEmpty ? "♪" : line.text)
                                        .font(isActive ? .title3.weight(.bold) : .body.weight(.medium))
                                        .foregroundStyle(isActive ? Color.primary : Color.secondary.opacity(doc.isSynced ? 0.55 : 0.9))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 2)
                                        .id(line.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if doc.isSynced {
                                                player.seek(to: line.startTime)
                                            }
                                        }
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                        }
                        .onChange(of: activeIndex) { _, newIndex in
                            guard scenePhase == .active, let idx = newIndex else { return }
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(idx, anchor: .center)
                            }
                        }
                    }

                    // Footer: source + timing offset adjustment
                    HStack {
                        Text(doc.isSynced ? "Synced • \(doc.source)" : "Plain • \(doc.source)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Spacer()

                        if doc.isSynced {
                            HStack(spacing: 8) {
                                Button("-0.5s") { player.lyricsOffset -= 0.5 }
                                Text(String(format: "%+.1fs", player.lyricsOffset))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button("+0.5s") { player.lyricsOffset += 0.5 }
                            }
                            .font(.caption2.weight(.semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
                }
            } else {
                ContentUnavailableView(
                    "No Lyrics Available",
                    systemImage: "quote.bubble",
                    description: Text("Could not find lyrics on LRCLib or Unison for this track.")
                )
            }
        }
        .onAppear {
            player.loadLyricsForCurrentTrack()
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            player.loadLyricsForCurrentTrack()
        }
    }
}
