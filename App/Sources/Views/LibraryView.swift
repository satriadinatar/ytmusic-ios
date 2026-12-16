import SwiftUI
import YTMCore

/// Library tab displaying Liked Songs, Listening History, and the user's YouTube Music playlists.
struct LibraryView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(AuthManager.self) private var auth
    @Environment(DownloadManager.self) private var downloads

    let onRequestSignIn: () -> Void

    @State private var playlists: [LibraryPlaylist] = []
    @State private var isLoading = false
    @State private var errorMessage: String? = nil
    @State private var isCIPreview = false

    var body: some View {
        NavigationStack {
            Group {
                if !auth.isSignedIn && !isCIPreview {
                    signedOutView
                } else if isLoading && playlists.isEmpty {
                    ProgressView("Loading your library...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section("Offline") {
                            NavigationLink {
                                DownloadsView()
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Downloads")
                                            .font(.body.weight(.semibold))
                                        Text(
                                            downloads.downloadedTracks.isEmpty
                                                ? "Save songs for airplane & commute mode"
                                                : "\(downloads.downloadedTracks.count) songs • \(downloads.totalSizeFormatted)"
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .foregroundStyle(.blue)
                                }
                            }
                        }

                        Section("Collection") {
                            NavigationLink(value: PlaylistDetailView.Source.likedSongs) {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Liked Songs")
                                            .font(.body.weight(.semibold))
                                        Text("Songs you've liked on YouTube Music")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: "heart.fill")
                                        .foregroundStyle(.red)
                                }
                            }

                            NavigationLink(value: PlaylistDetailView.Source.history) {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("History")
                                            .font(.body.weight(.semibold))
                                        Text("Recently played tracks")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: "clock.fill")
                                        .foregroundStyle(.orange)
                                }
                            }
                        }

                        if let error = errorMessage {
                            Section {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }

                        Section("Playlists") {
                            if playlists.isEmpty {
                                Text("No playlists found yet.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(playlists) { playlist in
                                    NavigationLink(
                                        value: PlaylistDetailView.Source.browse(
                                            browseId: playlist.id,
                                            title: playlist.title,
                                            subtitle: playlist.subtitle,
                                            artworkURL: playlist.artworkURL
                                        )
                                    ) {
                                        HStack(spacing: 12) {
                                            AsyncImage(url: playlist.artworkURL) { phase in
                                                switch phase {
                                                case .success(let image):
                                                    image.resizable().aspectRatio(contentMode: .fill)
                                                default:
                                                    RoundedRectangle(cornerRadius: 6)
                                                        .fill(Color.secondary.opacity(0.2))
                                                        .overlay {
                                                            Image(systemName: "music.note.list")
                                                                .foregroundStyle(.secondary)
                                                        }
                                                }
                                            }
                                            .frame(width: 48, height: 48)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(playlist.title)
                                                    .font(.body.weight(.medium))
                                                    .lineLimit(1)
                                                if !playlist.subtitle.isEmpty {
                                                    Text(playlist.subtitle)
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }
                                        }
                                        .padding(.vertical, 2)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
                    .refreshable {
                        await loadLibrary()
                    }
                }
            }
            .navigationTitle("Library")
            .toolbar {
                if auth.isSignedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Sign Out", role: .destructive) {
                            auth.signOut()
                            playlists = []
                        }
                        .font(.subheadline)
                    }
                }
            }
            .navigationDestination(for: PlaylistDetailView.Source.self) { source in
                PlaylistDetailView(source: source)
            }
            .task(id: auth.isSignedIn) {
                if loadCIPreviewIfNeeded() { return }
                if auth.isSignedIn {
                    await loadLibrary()
                }
            }
        }
    }

    private var signedOutView: some View {
        List {
            Section("Offline") {
                NavigationLink {
                    DownloadsView()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Downloads")
                                .font(.body.weight(.semibold))
                            Text(
                                downloads.downloadedTracks.isEmpty
                                    ? "Save songs for airplane & commute mode"
                                    : "\(downloads.downloadedTracks.count) songs • \(downloads.totalSizeFormatted)"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.blue)
                    }
                }
            }

            Section {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.house")
                        .font(.system(size: 38))
                        .foregroundStyle(.blue)
                    Text("Your YouTube Music Library")
                        .font(.headline)
                    Text("Sign in with Google to access Liked Songs, History, and your playlists. Your cookies are stored locally in iOS Keychain.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        onRequestSignIn()
                    } label: {
                        Label("Sign in with Google", systemImage: "person.crop.circle.badge.plus")
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
    }

    private func loadLibrary() async {
        isLoading = true
        errorMessage = nil
        do {
            playlists = try await player.api.fetchLibraryPlaylists()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadCIPreviewIfNeeded() -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("--ci-screen=library") else { return false }
        isCIPreview = true
        playlists = [
            LibraryPlaylist(id: "VLPL1", title: "Commute Synthwave", subtitle: "Playlist • 38 songs"),
            LibraryPlaylist(id: "VLPL2", title: "Late Night Focus", subtitle: "Playlist • 54 songs"),
            LibraryPlaylist(id: "VLPL3", title: "Weekend Roadtrip", subtitle: "Playlist • 29 songs"),
        ]
        return true
    }
}
