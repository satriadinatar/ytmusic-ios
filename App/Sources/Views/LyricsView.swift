import SwiftUI
import YTMCore

struct LyricsView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if player.isLoadingLyrics {
                ProgressView("Loading lyrics...")
                    .tint(.white)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let doc = player.currentLyrics, !doc.lines.isEmpty {
                let activeIndex = doc.activeLineIndex(at: player.currentTime, offset: player.lyricsOffset)

                VStack(spacing: 10) {
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 18) {
                                ForEach(doc.lines) { line in
                                    let isActive = doc.isSynced && activeIndex == line.id
                                    let isPast = doc.isSynced && (activeIndex.map { line.id < $0 } ?? false)
                                    Text(line.text.isEmpty ? "♪" : line.text)
                                        .font(isActive ? .title2.weight(.bold) : .title3.weight(.semibold))
                                        .foregroundStyle(
                                            isActive
                                                ? Color.white
                                                : Color.white.opacity(doc.isSynced ? (isPast ? 0.32 : 0.48) : 0.85)
                                        )
                                        .scaleEffect(isActive ? 1.02 : 1.0, anchor: .leading)
                                        .animation(.easeOut(duration: 0.22), value: isActive)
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
                            .padding(.horizontal, 24)
                            .padding(.vertical, 24)
                        }
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.08),
                                    .init(color: .black, location: 0.90),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .onChange(of: activeIndex) { _, newIndex in
                            guard scenePhase == .active, let idx = newIndex else { return }
                            withAnimation(.easeInOut(duration: 0.28)) {
                                proxy.scrollTo(idx, anchor: .center)
                            }
                        }
                    }

                    // Footer: source + timing offset adjustment
                    HStack {
                        Text(doc.isSynced ? "Synced • \(doc.source)" : "Plain • \(doc.source)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.6))

                        Spacer()

                        if doc.isSynced {
                            HStack(spacing: 8) {
                                Button("-0.5s") { player.lyricsOffset -= 0.5 }
                                Text(String(format: "%+.1fs", player.lyricsOffset))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                                Button("+0.5s") { player.lyricsOffset += 0.5 }
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .buttonStyle(.bordered)
                            .tint(.white.opacity(0.25))
                            .controlSize(.mini)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 4)
                }
            } else {
                ContentUnavailableView {
                    Label("No Lyrics Available", systemImage: "quote.bubble")
                        .foregroundStyle(.white)
                } description: {
                    Text("Could not find lyrics on LRCLib or Unison for this track.")
                        .foregroundStyle(.white.opacity(0.7))
                }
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
