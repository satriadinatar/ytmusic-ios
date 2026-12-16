import SwiftUI
import YTMCore

/// Home tab displaying YouTube Music shelves (Quick Picks, Listen Again, Mixes).
struct HomeView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(AuthManager.self) private var auth
    @Environment(DownloadManager.self) private var downloads

    let onRequestSignIn: () -> Void

    @State private var shelves: [HomeShelf] = []
    @State private var isLoading = false
    @State private var errorMessage: String? = nil
    @State private var didLoadOnce = false

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && shelves.isEmpty {
                    ProgressView("Loading Home feed...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = errorMessage, shelves.isEmpty {
                    ContentUnavailableView {
                        Label("Couldn't Load Home", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") {
                            Task { await loadHome() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            if !auth.isSignedIn {
                                signInBanner
                                    .padding(.horizontal)
                            }

                            ForEach(shelves) { shelf in
                                shelfSection(shelf)
                            }
                        }
                        .padding(.vertical, 12)
                    }
                    .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
                    .refreshable {
                        await Task {
                            await loadHome(forceRefresh: true)
                        }.value
                    }
                }
            }
            .navigationTitle("JstMusic")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if auth.isSignedIn {
                        Menu {
                            Label("Signed in to YouTube Music", systemImage: "checkmark.circle.fill")
                            Button(role: .destructive) {
                                auth.signOut()
                                Task { await loadHome() }
                            } label: {
                                Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        } label: {
                            Image(systemName: "person.crop.circle.fill")
                                .foregroundStyle(.blue)
                        }
                    } else {
                        Button("Sign In") {
                            onRequestSignIn()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.blue)
                    }
                }
            }
            .navigationDestination(for: PlaylistDetailView.Source.self) { source in
                PlaylistDetailView(source: source)
            }
            .task(id: auth.isSignedIn) {
                if loadCIPreviewIfNeeded() { return }
                if !didLoadOnce || auth.isSignedIn {
                    didLoadOnce = true
                    await loadHome()
                }
            }
        }
    }

    private var signInBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.badge.key.fill")
                .font(.title2)
                .foregroundStyle(.blue)

            VStack(alignment: .leading, spacing: 2) {
                Text("Personalize Your Home")
                    .font(.subheadline.weight(.semibold))
                Text("Sign in with Google for Quick Picks, Liked Songs, and playlists.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button("Sign In") {
                onRequestSignIn()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(.blue)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func shelfSection(_ shelf: HomeShelf) -> some View {
        let songsOnly = shelf.items.compactMap { card -> Track? in
            if case .song(let track) = card.kind { return track }
            return nil
        }

        VStack(alignment: .leading, spacing: 10) {
            Text(shelf.title)
                .font(.title3.weight(.bold))
                .padding(.horizontal)

            if songsOnly.count == shelf.items.count && !songsOnly.isEmpty {
                // Vertical compact list for Quick Picks songs (capped at 6 per shelf for clean scrolling)
                VStack(spacing: 6) {
                    ForEach(songsOnly.prefix(6)) { track in
                        Button {
                            player.play(track: track, in: songsOnly)
                        } label: {
                            TrackListRow(
                                track: track,
                                isCurrent: player.currentTrack?.id == track.id
                            )
                            .padding(.horizontal)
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
            } else {
                // Horizontal card carousel for Mixes, Albums, and Playlists
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(shelf.items) { card in
                            cardView(card, shelfSongs: songsOnly)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    @ViewBuilder
    private func cardView(_ card: BrowseCard, shelfSongs: [Track]) -> some View {
        switch card.kind {
        case .song(let track):
            Button {
                player.play(track: track, in: shelfSongs.isEmpty ? [track] : shelfSongs)
            } label: {
                cardContent(card)
            }
            .buttonStyle(.plain)

        case .playlist(let browseId), .album(let browseId):
            NavigationLink(
                value: PlaylistDetailView.Source.browse(
                    browseId: browseId,
                    title: card.title,
                    subtitle: card.subtitle,
                    artworkURL: card.artworkURL
                )
            ) {
                cardContent(card)
            }
            .buttonStyle(.plain)
        }
    }

    private func cardContent(_ card: BrowseCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: card.artworkURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.secondary.opacity(0.2))
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 144, height: 144)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)

            Text(card.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)

            if !card.subtitle.isEmpty {
                Text(card.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 144, alignment: .leading)
    }

    private func loadHome(forceRefresh: Bool = false) async {
        isLoading = true
        errorMessage = nil
        do {
            shelves = try await player.api.fetchHomeFeed(forceRefresh: forceRefresh)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadCIPreviewIfNeeded() -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("--ci-screen=home") else { return false }
        let quickTracks = [
            Track(id: "demo-1", title: "Get Lucky", artist: "Daft Punk, Pharrell Williams", album: "Random Access Memories", durationSeconds: 248),
            Track(id: "demo-2", title: "Instant Crush", artist: "Daft Punk, Julian Casablancas", album: "Random Access Memories", durationSeconds: 337),
            Track(id: "demo-3", title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", durationSeconds: 200),
            Track(id: "demo-4", title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming", durationSeconds: 243),
        ]
        shelves = [
            HomeShelf(
                id: "quick-picks",
                title: "Quick picks",
                items: quickTracks.map {
                    BrowseCard(id: $0.id, title: $0.title, subtitle: $0.artist, artworkURL: $0.artworkURL, kind: .song($0))
                }
            ),
            HomeShelf(
                id: "mixes",
                title: "Mixed for you",
                items: [
                    BrowseCard(id: "VLRDCLAK1", title: "My Supermix", subtitle: "Daft Punk, M83, The Weeknd", kind: .playlist(browseId: "VLRDCLAK1")),
                    BrowseCard(id: "VLRDCLAK2", title: "Commute Mix", subtitle: "Synthwave & Indie Electronic", kind: .playlist(browseId: "VLRDCLAK2")),
                    BrowseCard(id: "VLRDCLAK3", title: "Discover Mix", subtitle: "Updated every Wednesday", kind: .playlist(browseId: "VLRDCLAK3")),
                ]
            ),
        ]
        return true
    }
}
