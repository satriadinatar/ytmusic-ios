import SwiftUI
import WebKit
import YTMCore

/// Modal Google Sign-In sheet using a temporary `WKWebView` that is destroyed immediately
/// after capturing YouTube Music `SAPISID` cookies into iOS Keychain.
struct GoogleLoginSheet: View {
    @Environment(\.dismiss) private var dismiss

    let onSignedIn: (YTMAuthSession) -> Void

    @State private var isLoading = true
    @State private var statusText = "Sign in to your Google account for YouTube Music"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(.red)
                }

                GoogleAuthWebView(
                    isLoading: $isLoading,
                    statusText: $statusText,
                    onCapturedSession: { session in
                        onSignedIn(session)
                        dismiss()
                    }
                )
            }
            .navigationTitle("Sign in to YouTube Music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial)
            }
        }
    }
}

private struct GoogleAuthWebView: UIViewRepresentable {
    @Binding var isLoading: Bool
    @Binding var statusText: String
    let onCapturedSession: (YTMAuthSession) -> Void

    private static let loginURL = URL(
        string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F"
    )!

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        webView.load(URLRequest(url: Self.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: GoogleAuthWebView
        private var didCapture = false

        init(parent: GoogleAuthWebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                parent.isLoading = true
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                parent.isLoading = false
                checkCookiesIfOnYouTubeMusic(webView)
            }
        }

        @MainActor
        private func checkCookiesIfOnYouTubeMusic(_ webView: WKWebView) {
            guard !didCapture,
                  let host = webView.url?.host?.lowercased(),
                  host.contains("music.youtube.com")
            else { return }

            parent.statusText = "Saving YouTube Music session..."
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self else { return }
                let ytCookies = cookies.filter { cookie in
                    let domain = cookie.domain.lowercased()
                    return domain.contains("youtube.com") || domain.contains("music.youtube.com")
                }

                // Deduplicate by cookie name (prefer music.youtube.com / .youtube.com latest)
                var byName: [String: String] = [:]
                for cookie in ytCookies {
                    byName[cookie.name] = cookie.value
                }

                let header = byName
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: "; ")

                let session = YTMAuthSession(cookieHeader: header)
                guard session.hasAuthCookie else { return }

                Task { @MainActor in
                    guard !self.didCapture else { return }
                    self.didCapture = true
                    self.parent.onCapturedSession(session)
                }
            }
        }
    }
}
