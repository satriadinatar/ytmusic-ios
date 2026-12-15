import SwiftUI

@main
struct YTMApp: App {
    @State private var player = AudioPlayerManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(player)
                .preferredColorScheme(.dark)
        }
    }
}
