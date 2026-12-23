import SwiftUI
import YTMCore

/// Home tab displaying YouTube Music mood/activity chips, horizontal paged Quick Picks,
/// infinite-scroll continuation shelves, artist cards, and Charts (Top 100 Indonesia / Global).
struct HomeView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(AuthManager.self) private var auth
    @Environment(DownloadManager.self) private var downloads

    let onRequestSignIn: () -> Void

    @State private var chips: [BrowseChip] = []
    @State private var selectedChipParams: String? = nil
    @State private var shelves: [HomeShelf] = []
    @State private var continuationToken: String? = nil
    @State private var continuationPageIndex = 1

    @State private var chartsScope: ChartsScope = .indonesia
    @State private var charts: ChartsResult? = nil
    @State private var isLoadingCharts = false

    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String? = nil
    @State private var didLoadOnce = false

    private enum ChartsScope: String, CaseIterable, Identifiable {
        case indonesia = "ID"
        case global = "ZZ"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .indonesia: return "Indonesia"
            case .global: return "Global"
            }
        }
    }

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
                            Task { await loadHome(params: selectedChipParams) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            if !chips.isEmpty {
                                moodChipsBar
                            }

                            if !auth.isSignedIn {
                                signInBanner
                                    .padding(.horizontal)
                            }

                            ForEach(Array(shelves.enumerated()), id: \.element.id) { index, shelf in
                                shelfSection(shelf)
                                    .onAppear {
                                        if index >= shelves.count - 2 {
                                            Task { await loadMoreShelves() }
                                        }
                                    }
                            }

                            if isLoadingMore {
                                HStack {
                                    Spacer()
                                    ProgressView("Loading more shelves...")
                                        .font(.caption)
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                            }

                            chartsSection
                        }
                        .padding(.vertical, 12)
                    }
                    .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
                    .refreshable {
                        await Task {
                            await loadHome(params: selectedChipParams, forceRefresh: true)
                            await loadCharts(scope: chartsScope)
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
                                Task { await loadHome(params: nil, forceRefresh: true) }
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
                    await loadHome(params: selectedChipParams)
                    await loadCharts(scope: chartsScope)
                }
            }
        }
    }

    // MARK: - Mood / Activity Chips

    private var moodChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    let active = chip.isSelected
                    Button {
                        let nextParams = chip.params
                        selectedChipParams = active ? nil : nextParams
                        Task { await loadHome(params: nextParams, forceRefresh: false) }
                    } label: {
                        Text(chip.title)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                active ? Color.white : Color.secondary.opacity(0.18),
                                in: Capsule()
                            )
                            .foregroundStyle(active ? Color.black : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Charts / Top 100

    private var chartsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Charts & Top 100")
                    .font(.title3.weight(.bold))
                Spacer()
                Picker("Region", selection: $chartsScope) {
                    ForEach(ChartsScope.allCases) { scope in
                        Text(scope.label).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 164)
                .onChange(of: chartsScope) { _, newScope in
                    Task { await loadCharts(scope: newScope) }
                }
            }
            .padding(.horizontal)

            if isLoadingCharts && (charts?.isEmpty ?? true) {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else if let charts, !charts.isEmpty {
                if !charts.topSongs.isEmpty {
                    pagedSongColumns(Array(charts.topSongs.prefix(16)), startRadio: false)
                }
                if !charts.playlists.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(charts.playlists) { card in
                                cardView(card, shelfSongs: [])
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    // MARK: - Sign-in Banner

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

    // MARK: - Shelves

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

            if songsOnly.count == shelf.items.count && songsOnly.count >= 4 {
                // Horizontal paged 4-row columns like YouTube Music Quick Picks
                pagedSongColumns(songsOnly, startRadio: true)
            } else {
                // Horizontal card carousel for Mixes, Albums, Playlists, and Artists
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

    private func pagedSongColumns(_ songs: [Track], startRadio: Bool) -> some View {
        let columns = stride(from: 0, to: songs.count, by: 4).map { start in
            Array(songs[start..<min(start + 4, songs.count)])
        }

        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(column) { track in
                            Button {
                                if startRadio {
                                    player.playSongAndStartRadio(track)
                                } else {
                                    player.play(track: track, in: songs)
                                }
                            } label: {
                                TrackListRow(
                                    track: track,
                                    isCurrent: player.currentTrack?.id == track.id
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    player.playSongAndStartRadio(track)
                                } label: {
                                    Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
                                }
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
                    .frame(width: 304, alignment: .leading)
                }
            }
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func cardView(_ card: BrowseCard, shelfSongs: [Track]) -> some View {
        switch card.kind {
        case .song(let track):
            Button {
                player.playSongAndStartRadio(track)
            } label: {
                cardContent(card)
            }
            .buttonStyle(.plain)

        case .playlist(let browseId), .album(let browseId), .artist(let browseId):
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
        VStack(alignment: card.isRoundArtwork ? .center : .leading, spacing: 6) {
            AsyncImage(url: card.artworkURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    Color.secondary.opacity(0.2)
                        .overlay {
                            Image(systemName: card.isRoundArtwork ? "person.fill" : "music.note")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 144, height: 144)
            .clipShape(card.isRoundArtwork ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
            .overlay {
                if card.isRoundArtwork {
                    Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                }
            }
            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)

            Text(card.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(card.isRoundArtwork ? .center : .leading)

            if !card.subtitle.isEmpty {
                Text(card.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 144, alignment: card.isRoundArtwork ? .center : .leading)
    }

    // MARK: - Data Loading

    private func loadHome(params: String?, forceRefresh: Bool = false) async {
        isLoading = true
        errorMessage = nil
        continuationPageIndex = 1
        do {
            let page = try await player.api.fetchHomePage(params: params, forceRefresh: forceRefresh)
            if !page.chips.isEmpty {
                chips = page.chips
            }
            shelves = page.shelves
            continuationToken = page.continuation
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMoreShelves() async {
        guard !isLoadingMore, let token = continuationToken else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let next = try await player.api.fetchHomeMore(continuation: token, pageIndex: continuationPageIndex)
            continuationPageIndex += 1
            let existingTitles = Set(shelves.map { $0.title.lowercased() })
            let fresh = next.shelves.filter { !existingTitles.contains($0.title.lowercased()) }
            shelves.append(contentsOf: fresh)
            continuationToken = next.continuation
        } catch {
            // Non-fatal continuation error
        }
    }

    private func loadCharts(scope: ChartsScope) async {
        isLoadingCharts = true
        defer { isLoadingCharts = false }
        if let result = try? await player.api.fetchCharts(countryCode: scope.rawValue) {
            charts = result
        }
    }

    private func loadCIPreviewIfNeeded() -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("--ci-screen=home") else { return false }
        chips = [
            BrowseChip(title: "Energize"),
            BrowseChip(title: "Relax"),
            BrowseChip(title: "Commute"),
            BrowseChip(title: "Focus"),
        ]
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
