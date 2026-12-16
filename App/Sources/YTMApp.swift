import SwiftUI
import YTMCore

@main
struct YTMApp: App {
    @State private var player: AudioPlayerManager
    @State private var auth: AuthManager

    init() {
        let api = InnerTubeClient()
        let playerManager = AudioPlayerManager(api: api)
        let authManager = AuthManager(api: api)
        _player = State(initialValue: playerManager)
        _auth = State(initialValue: authManager)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(player)
                .environment(auth)
                .preferredColorScheme(.dark)
        }
    }
}
