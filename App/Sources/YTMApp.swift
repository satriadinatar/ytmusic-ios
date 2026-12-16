import SwiftUI
import YTMCore

@main
struct YTMApp: App {
    @State private var player: AudioPlayerManager
    @State private var auth: AuthManager
    @State private var downloads: DownloadManager

    init() {
        let api = InnerTubeClient()
        let playerManager = AudioPlayerManager(api: api)
        let authManager = AuthManager(api: api)
        let downloadManager = DownloadManager(api: api, lyricsClient: playerManager.lyricsClient)
        playerManager.offlineAudioLookup = { videoId in
            downloadManager.localAudioURL(for: videoId)
        }
        _player = State(initialValue: playerManager)
        _auth = State(initialValue: authManager)
        _downloads = State(initialValue: downloadManager)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(player)
                .environment(auth)
                .environment(downloads)
                .preferredColorScheme(.dark)
        }
    }
}
