import SwiftUI
import YTMCore

/// YouTube Music-style Search tab with live debounced autocomplete suggestions,
/// suggested top hits, recent local history, filter chips (All, Songs, Artists, Albums,
/// Playlists, Videos), Top Result card, infinite pagination, and instant Radio start.
struct SearchView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(DownloadManager.self) private var downloads

    private static let recentKey = "jstmusic_recent_searches"

    @State private var searchQuery = ""
    @State private var submittedQuery = ""
    @State private var selectedFilter: SearchFilter = .all
    /// Search mode is active. Setting this to false makes iOS erase the typed text.
    @State private var isSearchPresented = false

    // Live autocomplete
    @State private var suggestions = SearchSuggestionsResult()
    @State private var suggestionTask: Task<Void, Never>? = nil
    @State private var recentSearches: [String] = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []

    // Results per active filter
    @State private var leadResult: SearchLeadResult? = nil
    @State private var trackResults: [Track] = []
    @State private var cardResults: [SearchHit] = []
    @State private var continuationToken: String? = nil

    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var searchError: String? = nil
    @State private var hasSubmitted = false
    @State private var searchGeneration = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if hasSubmitted && !submittedQuery.isEmpty {
                    filterChipBar
                }

                Group {
                    if shouldShowSuggestions {
                        suggestionsList
                    } else if isSearching && isCurrentFilterEmpty {
                        ProgressView("Searching YouTube Music...")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if !hasSubmitted {
                        emptyIdleView
                    } else if let error = searchError, isCurrentFilterEmpty {
                        ContentUnavailableView {
                            Label("Search Failed", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(error)
                        } actions: {
                            Button("Retry") {
                                Task { await executeSearch(query: submittedQuery, filter: selectedFilter) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.blue)
                        }
                    } else if isCurrentFilterEmpty {
                        ContentUnavailableView.search(text: submittedQuery)
                    } else {
                        resultsContent
                    }
                }
            }
            .navigationTitle("Search")
            .searchable(
                text: $searchQuery,
                isPresented: $isSearchPresented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Songs, artists, albums, playlists"
            )
            .onChange(of: searchQuery) { _, newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    suggestionTask?.cancel()
                    suggestions = SearchSuggestionsResult()
                    hasSubmitted = false
                    submittedQuery = ""
                    clearResults()
                    return
                }
                if trimmed != submittedQuery {
                    scheduleSuggestions(for: trimmed)
                }
            }
            .onSubmit(of: .search) {
                submitQuery(searchQuery)
            }
            .navigationDestination(for: PlaylistDetailView.Source.self) { source in
                PlaylistDetailView(source: source)
            }
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("--ci-screen=search") && !hasSubmitted {
                    trackResults = player.queue
                    searchQuery = "Daft Punk"
                    submittedQuery = "Daft Punk"
                    selectedFilter = .songs
                    hasSubmitted = true
                }
            }
        }
    }

    private var shouldShowSuggestions: Bool {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !hasSubmitted || (isSearchPresented && trimmed != submittedQuery)
    }

    private var isCurrentFilterEmpty: Bool {
        switch selectedFilter {
        case .all:
            return leadResult?.isEmpty ?? true
        case .songs, .videos:
            return trackResults.isEmpty
        case .artists, .albums, .playlists:
            return cardResults.isEmpty
        }
    }

    // MARK: - Filter Chips

    private var filterChipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchFilter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    Button {
                        guard selectedFilter != filter else { return }
                        selectedFilter = filter
                        Task { await executeSearch(query: submittedQuery, filter: filter) }
                    } label: {
                        Text(filter.title)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Color.blue : Color.secondary.opacity(0.18),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Idle / Recent Searches

    private var emptyIdleView: some View {
        Group {
            if recentSearches.isEmpty {
                ContentUnavailableView {
                    Label("Search YouTube Music", systemImage: "magnifyingglass")
                } description: {
                    Text("Get live suggestions, top results, artists, albums, and start a matching radio queue from any song.")
                }
            } else {
                List {
                    Section {
                        ForEach(recentSearches, id: \.self) { term in
                            HStack(spacing: 12) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.secondary)
                                Text(term)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.left")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                searchQuery = term
                                submitQuery(term)
                            }
                        }
                        .onDelete { offsets in
                            recentSearches.remove(atOffsets: offsets)
                            saveRecentSearches()
                        }
                    } header: {
                        HStack {
                            Text("Recent Searches")
                            Spacer()
                            Button("Clear") {
                                recentSearches = []
                                saveRecentSearches()
                            }
                            .font(.caption)
                        }
                    }
                }
                .listStyle(.plain)
                .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
            }
        }
    }

    // MARK: - Live Suggestions

    private var suggestionsList: some View {
        List {
            if !suggestions.queries.isEmpty {
                Section {
                    ForEach(suggestions.queries) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.isHistory ? "clock.arrow.circlepath" : "magnifyingglass")
                                .foregroundStyle(.secondary)
                            Text(item.text)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                searchQuery = item.text
                            } label: {
                                Image(systemName: "arrow.up.left")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            searchQuery = item.text
                            submitQuery(item.text)
                        }
                    }
                }
            }

            if !suggestions.hits.isEmpty {
                Section("Quick Matches") {
                    ForEach(suggestions.hits) { hit in
                        searchHitRow(hit, radioOnPlay: true)
                    }
                }
            }

            if suggestions.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    Text("Search for \"\(searchQuery)\"")
                        .foregroundStyle(.primary)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    submitQuery(searchQuery)
                }
            }
        }
        .listStyle(.plain)
        .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
    }

    // MARK: - Search Results

    @ViewBuilder
    private var resultsContent: some View {
        switch selectedFilter {
        case .all:
            if let lead = leadResult {
                leadResultsList(lead)
            }
        case .songs, .videos:
            trackResultsList
        case .artists, .albums, .playlists:
            cardResultsList
        }
    }

    private func leadResultsList(_ lead: SearchLeadResult) -> some View {
        List {
            if let corrected = lead.showingFor ?? lead.didYouMean {
                Section {
                    Button {
                        searchQuery = corrected
                        submitQuery(corrected)
                    } label: {
                        HStack(spacing: 6) {
                            Text(lead.showingFor != nil ? "Showing results for" : "Did you mean")
                                .foregroundStyle(.secondary)
                            Text(corrected)
                                .fontWeight(.semibold)
                                .foregroundStyle(.blue)
                        }
                        .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let top = lead.topResult {
                Section("Top Result") {
                    topResultCard(top)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                }
            }

            if !lead.songs.isEmpty {
                Section {
                    ForEach(lead.songs.prefix(6)) { track in
                        trackRowButton(track, playInList: nil)
                    }
                } header: {
                    HStack {
                        Text("Songs")
                        Spacer()
                        Button("See all") {
                            selectedFilter = .songs
                            Task { await executeSearch(query: submittedQuery, filter: .songs) }
                        }
                        .font(.caption)
                    }
                }
            }

            if !lead.artists.isEmpty {
                Section("Artists") {
                    ForEach(lead.artists.prefix(4)) { hit in
                        searchHitRow(hit, radioOnPlay: true)
                    }
                }
            }

            if !lead.albums.isEmpty {
                Section("Albums") {
                    ForEach(lead.albums.prefix(4)) { hit in
                        searchHitRow(hit, radioOnPlay: true)
                    }
                }
            }

            if !lead.playlists.isEmpty {
                Section("Playlists") {
                    ForEach(lead.playlists.prefix(4)) { hit in
                        searchHitRow(hit, radioOnPlay: true)
                    }
                }
            }
        }
        .listStyle(.plain)
        .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
    }

    @ViewBuilder
    private func topResultCard(_ hit: SearchHit) -> some View {
        switch hit.kind {
        case .song(let track):
            Button {
                player.playSongAndStartRadio(track)
            } label: {
                topResultCardBody(hit, showPlayButton: true)
            }
            .buttonStyle(.plain)

        case .artist(let id), .album(let id), .playlist(let id):
            NavigationLink(
                value: PlaylistDetailView.Source.browse(
                    browseId: id,
                    title: hit.title,
                    subtitle: hit.subtitle,
                    artworkURL: hit.artworkURL
                )
            ) {
                topResultCardBody(hit, showPlayButton: false)
            }
            .buttonStyle(.plain)
        }
    }

    private func topResultCardBody(_ hit: SearchHit, showPlayButton: Bool) -> some View {
        HStack(spacing: 14) {
            AsyncImage(url: hit.artworkURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    Color.secondary.opacity(0.25)
                        .overlay {
                            Image(systemName: hit.isRoundArtwork ? "person.fill" : "music.note")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 72, height: 72)
            .clipShape(hit.isRoundArtwork ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(hit.title)
                        .font(.headline)
                        .lineLimit(2)
                    if hit.isExplicit {
                        Text("E")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.25), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                Text(hit.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if showPlayButton {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.blue)
            }
        }
        .padding(14)
        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var trackResultsList: some View {
        List {
            if let error = searchError ?? player.errorMessage {
                Section {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section(selectedFilter.title) {
                ForEach(trackResults) { track in
                    trackRowButton(track, playInList: nil)
                        .onAppear {
                            if track.id == trackResults.last?.id {
                                Task { await loadMore() }
                            }
                        }
                }
            }

            if isLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
    }

    private var cardResultsList: some View {
        List {
            ForEach(cardResults) { hit in
                searchHitRow(hit, radioOnPlay: true)
                    .onAppear {
                        if hit.id == cardResults.last?.id {
                            Task { await loadMore() }
                        }
                    }
            }

            if isLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
    }

    private func trackRowButton(_ track: Track, playInList: [Track]?) -> some View {
        Button {
            if let list = playInList {
                player.play(track: track, in: list)
            } else {
                player.playSongAndStartRadio(track)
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
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                player.playNextInQueue(track)
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
            .tint(.indigo)
        }
    }

    @ViewBuilder
    private func searchHitRow(_ hit: SearchHit, radioOnPlay: Bool) -> some View {
        switch hit.kind {
        case .song(let track):
            Button {
                if radioOnPlay {
                    player.playSongAndStartRadio(track)
                } else {
                    player.play(track: track, in: [track])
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
            }

        case .artist(let browseId), .album(let browseId), .playlist(let browseId):
            NavigationLink(
                value: PlaylistDetailView.Source.browse(
                    browseId: browseId,
                    title: hit.title,
                    subtitle: hit.subtitle,
                    artworkURL: hit.artworkURL
                )
            ) {
                HStack(spacing: 12) {
                    AsyncImage(url: hit.artworkURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        default:
                            Color.secondary.opacity(0.2)
                                .overlay {
                                    Image(systemName: hit.isRoundArtwork ? "person.fill" : "music.note.list")
                                        .foregroundStyle(.secondary)
                                }
                        }
                    }
                    .frame(width: 48, height: 48)
                    .clipShape(hit.isRoundArtwork ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous)))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(hit.title)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Text(hit.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Networking Actions

    private func scheduleSuggestions(for query: String) {
        suggestionTask?.cancel()
        suggestionTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            if let res = try? await player.api.fetchSearchSuggestions(input: query),
               !Task.isCancelled {
                suggestions = res
            }
        }
    }

    private func submitQuery(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        suggestionTask?.cancel()
        submittedQuery = trimmed
        hasSubmitted = true
        // Hide only the keyboard; search mode stays on so the query remains visible.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        recordRecentSearch(trimmed)
        Task { await executeSearch(query: trimmed, filter: selectedFilter) }
    }

    private func executeSearch(query: String, filter: SearchFilter) async {
        searchGeneration += 1
        let generation = searchGeneration
        clearResults()
        isSearching = true

        // A slower, older request must not overwrite the results of a newer one.
        do {
            switch filter {
            case .all:
                let lead = try await player.api.searchLead(query: query)
                guard generation == searchGeneration else { return }
                leadResult = lead
            case .songs:
                let page = try await player.api.searchSongs(query: query)
                guard generation == searchGeneration else { return }
                trackResults = page.tracks
                continuationToken = page.continuation
            case .videos:
                let page = try await player.api.searchVideos(query: query)
                guard generation == searchGeneration else { return }
                trackResults = page.tracks
                continuationToken = page.continuation
            case .artists, .albums, .playlists:
                let page = try await player.api.searchCards(query: query, filter: filter)
                guard generation == searchGeneration else { return }
                cardResults = page.items
                continuationToken = page.continuation
            }
        } catch {
            guard generation == searchGeneration else { return }
            searchError = error.localizedDescription
        }
        isSearching = false
    }

    private func loadMore() async {
        guard !isLoadingMore, let token = continuationToken else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            switch selectedFilter {
            case .songs:
                let page = try await player.api.searchSongs(query: submittedQuery, continuation: token)
                let existing = Set(trackResults.map(\.id))
                trackResults.append(contentsOf: page.tracks.filter { !existing.contains($0.id) })
                continuationToken = page.continuation
            case .videos:
                let page = try await player.api.searchVideos(query: submittedQuery, continuation: token)
                let existing = Set(trackResults.map(\.id))
                trackResults.append(contentsOf: page.tracks.filter { !existing.contains($0.id) })
                continuationToken = page.continuation
            case .artists, .albums, .playlists:
                let page = try await player.api.searchCards(query: submittedQuery, filter: selectedFilter, continuation: token)
                let existing = Set(cardResults.map(\.id))
                cardResults.append(contentsOf: page.items.filter { !existing.contains($0.id) })
                continuationToken = page.continuation
            case .all:
                break
            }
        } catch {
            // Non-fatal pagination error
        }
    }

    private func clearResults() {
        leadResult = nil
        trackResults = []
        cardResults = []
        continuationToken = nil
        searchError = nil
    }

    private func recordRecentSearch(_ query: String) {
        recentSearches.removeAll { $0.caseInsensitiveCompare(query) == .orderedSame }
        recentSearches.insert(query, at: 0)
        if recentSearches.count > 12 {
            recentSearches = Array(recentSearches.prefix(12))
        }
        saveRecentSearches()
    }

    private func saveRecentSearches() {
        UserDefaults.standard.set(recentSearches, forKey: Self.recentKey)
    }
}
