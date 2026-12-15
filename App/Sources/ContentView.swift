import SwiftUI
import YTMCore

struct ContentView: View {
    @Environment(AudioPlayerManager.self) private var player

    @State private var queue: [Track] = [
        Track(id: "demo-1", title: "Demo Track 1", artist: "Artist A", album: "Album 1", durationSeconds: 210),
        Track(id: "demo-2", title: "Demo Track 2", artist: "Artist A", album: "Album 1", durationSeconds: 195),
        Track(id: "demo-3", title: "Demo Track 3", artist: "Artist B", album: "Album 2", durationSeconds: 240),
        Track(id: "demo-4", title: "Demo Track 4", artist: "Artist C", album: "Album 3", durationSeconds: 185),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section("Commute Queue (Starter)") {
                    ForEach(queue) { track in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.headline)
                            Text(track.artist)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Status") {
                    LabeledContent("Audio Engine", value: player.isPlaying ? "Playing" : "Idle")
                    LabeledContent("Build Target", value: "iOS 17+ Native SwiftUI")
                }
            }
            .navigationTitle("ytmusic-ios")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        queue = DitheredShuffle.shuffle(queue, previousArtist: player.currentTrack?.artist)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                }
            }
        }
    }
}
