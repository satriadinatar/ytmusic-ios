import SwiftUI
import YTMCore

struct ContentView: View {
    enum Tab: Hashable {
        case home
        case search
        case library
    }

    @Environment(AudioPlayerManager.self) private var player
    @Environment(AuthManager.self) private var auth

    @State private var selectedTab: Tab = .home
    @State private var showNowPlaying = false
    @State private var startSheetWithLyrics = false
    @State private var showGoogleLogin = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                HomeView(onRequestSignIn: { showGoogleLogin = true })
                    .tabItem {
                        Label("Home", systemImage: "house.fill")
                    }
                    .tag(Tab.home)

                SearchTabView()
                    .tabItem {
                        Label("Search", systemImage: "magnifyingglass")
                    }
                    .tag(Tab.search)

                LibraryView(onRequestSignIn: { showGoogleLogin = true })
                    .tabItem {
                        Label("Library", systemImage: "music.note.list")
                    }
                    .tag(Tab.library)
            }
            .tint(.blue)

            if player.currentTrack != nil {
                MiniPlayerBar {
                    startSheetWithLyrics = false
                    showNowPlaying = true
                }
                .padding(.bottom, 54)
            }
        }
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingSheet(initialShowLyrics: startSheetWithLyrics)
        }
        .sheet(isPresented: $showGoogleLogin) {
            GoogleLoginSheet { session in
                auth.saveSession(session)
            }
        }
        .onAppear {
            if let screen = player.loadPreviewStateIfNeeded() {
                switch screen {
                case "home":
                    selectedTab = .home
                case "library":
                    selectedTab = .library
                case "search":
                    selectedTab = .search
                case "nowplaying":
                    selectedTab = .search
                    startSheetWithLyrics = false
                    showNowPlaying = true
                case "lyrics":
                    selectedTab = .search
                    startSheetWithLyrics = true
                    showNowPlaying = true
                default:
                    selectedTab = .home
                }
            }
        }
    }
}

private struct SearchTabView: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(DownloadManager.self) private var downloads

    @State private var searchQuery = ""
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var searchError: String? = nil

    var body: some View {
        NavigationStack {
            Group {
                if isSearching && results.isEmpty {
                    ProgressView("Searching YouTube Music...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if results.isEmpty {
                    ContentUnavailableView {
                        Label("Search YouTube Music", systemImage: "magnifyingglass")
                    } description: {
                        Text("Find songs to play with hardware-decoded AAC/HLS audio and background commute controls.")
                    }
                } else {
                    List {
                        if let error = searchError ?? player.errorMessage {
                            Section {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }

                        Section("Songs") {
                            ForEach(results) { track in
                                Button {
                                    player.play(track: track, in: results)
                                } label: {
                                    TrackListRow(
                                        track: track,
                                        isCurrent: player.currentTrack?.id == track.id
                                    )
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
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        player.playNextInQueue(track)
                                    } label: {
                                        Label("Play Next", systemImage: "text.insert")
                                    }
                                    .tint(.indigo)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .safeAreaPadding(.bottom, player.currentTrack == nil ? 0 : 76)
                }
            }
            .navigationTitle("Search")
            .searchable(text: $searchQuery, prompt: "Songs, artists, albums")
            .onSubmit(of: .search) {
                Task { await performSearch() }
            }
            .toolbar {
                if !player.queue.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            player.toggleShuffle()
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                    }
                }
            }
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("--ci-screen=search") && results.isEmpty {
                    results = player.queue
                    searchQuery = "Daft Punk"
                }
            }
        }
    }

    private func performSearch() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        isSearching = true
        searchError = nil
        do {
            let page = try await player.api.searchSongs(query: query)
            results = page.tracks
        } catch {
            searchError = error.localizedDescription
        }
        isSearching = false
    }
}
