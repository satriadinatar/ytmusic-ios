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

                SearchView()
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

