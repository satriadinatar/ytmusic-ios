import Foundation
import Observation
import WebKit
import YTMCore

/// Coordinates Google sign-in state between iOS Keychain, `WKWebView`, and `InnerTubeClient`.
@MainActor
@Observable
final class AuthManager {
    private let api: InnerTubeClient
    private(set) var session: YTMAuthSession?

    var isSignedIn: Bool {
        session?.hasAuthCookie == true
    }

    init(api: InnerTubeClient) {
        self.api = api
        let stored = KeychainStore.loadSession()
        self.session = stored
        Task {
            await api.setAuthSession(stored)
        }
    }

    func saveSession(_ newSession: YTMAuthSession) {
        session = newSession
        KeychainStore.saveSession(newSession)
        Task {
            await api.setAuthSession(newSession)
        }
    }

    func signOut() {
        session = nil
        KeychainStore.deleteSession()
        Task {
            await api.setAuthSession(nil)
            let store = WKWebsiteDataStore.default()
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            await store.removeData(ofTypes: types, modifiedSince: .distantPast)
        }
    }
}
