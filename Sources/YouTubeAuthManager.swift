import Foundation
import CryptoKit
import WebKit
import SwiftUI

@MainActor
final class YouTubeAuthManager: ObservableObject {
    static let shared = YouTubeAuthManager()

    @Published var isSignedIn: Bool = false
    @Published var accountLabel: String = "Not Signed In"

    private let cookieKey = "sonora_yt_cookie_header_v1"
    private let sapisidKey = "sonora_yt_sapisid_v1"
    private let accountKey = "sonora_yt_account_label_v1"

    private init() {
        if let c = UserDefaults.standard.string(forKey: cookieKey), !c.isEmpty,
           let s = UserDefaults.standard.string(forKey: sapisidKey), !s.isEmpty {
            isSignedIn = true
            accountLabel = UserDefaults.standard.string(forKey: accountKey) ?? "YouTube Music Account"
            AppLogger.shared.log(.auth, "Restored saved YouTube Music session")
        }
    }

    nonisolated var cookieHeader: String? {
        UserDefaults.standard.string(forKey: "sonora_yt_cookie_header_v1")
    }

    nonisolated var sapisid: String? {
        UserDefaults.standard.string(forKey: "sonora_yt_sapisid_v1")
    }

    nonisolated private func cookieValue(named name: String) -> String? {
        guard let header = cookieHeader, !header.isEmpty else { return nil }
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(name + "=") {
                let val = String(trimmed.dropFirst(name.count + 1))
                if !val.isEmpty { return val }
            }
        }
        return nil
    }

    nonisolated private func sha1Hex(_ input: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated func sapisidHashHeader(origin: String = "https://music.youtube.com") -> String? {
        let ts = Int(Date().timeIntervalSince1970)
        var parts: [String] = []

        // Parse all 3 Google SAPISID variants directly from saved cookies so like/dislike mutations never 401/403
        let sidLegacy = cookieValue(named: "SAPISID") ?? sapisid
        let sid1P = cookieValue(named: "__Secure-1PAPISID")
        let sid3P = cookieValue(named: "__Secure-3PAPISID")

        if let s = sidLegacy, !s.isEmpty {
            parts.append("SAPISIDHASH \(ts)_\(sha1Hex("\(ts) \(s) \(origin)"))")
        }
        if let s1 = sid1P, !s1.isEmpty {
            parts.append("SAPISID1PHASH \(ts)_\(sha1Hex("\(ts) \(s1) \(origin)"))")
        }
        if let s3 = sid3P, !s3.isEmpty {
            parts.append("SAPISID3PHASH \(ts)_\(sha1Hex("\(ts) \(s3) \(origin)"))")
        }

        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ")
    }

    func saveSession(cookies: [HTTPCookie]) {
        let ytCookies = cookies.filter {
            $0.domain.contains("youtube.com") || $0.domain.contains("google.com")
        }
        guard !ytCookies.isEmpty else { return }

        let sapisidCookie = ytCookies.first(where: { $0.name == "SAPISID" })
            ?? ytCookies.first(where: { $0.name == "__Secure-3PAPISID" })
            ?? ytCookies.first(where: { $0.name == "__Secure-1PAPISID" })

        guard let sidValue = sapisidCookie?.value, !sidValue.isEmpty else { return }

        // Deduplicate by name, preferring youtube.com cookies
        var map: [String: String] = [:]
        for c in ytCookies {
            if c.domain.contains("youtube.com") || map[c.name] == nil {
                map[c.name] = c.value
            }
        }
        let header = map.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")

        UserDefaults.standard.set(header, forKey: cookieKey)
        UserDefaults.standard.set(sidValue, forKey: sapisidKey)
        UserDefaults.standard.set("Signed in to YouTube Music", forKey: accountKey)

        isSignedIn = true
        accountLabel = "Signed in to YouTube Music"
        AppLogger.shared.log(.auth, "Captured YouTube Music session (\(map.count) cookies, SAPISID OK)")
    }

    func signOut() {
        UserDefaults.standard.removeObject(forKey: cookieKey)
        UserDefaults.standard.removeObject(forKey: sapisidKey)
        UserDefaults.standard.removeObject(forKey: accountKey)
        isSignedIn = false
        accountLabel = "Not Signed In"

        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records) {}
        }
        AppLogger.shared.log(.auth, "Signed out of YouTube Music")
    }
}

struct YouTubeLoginSheet: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var auth = YouTubeAuthManager.shared
    @State private var statusText: String = "Sign in with your Google account"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: auth.isSignedIn ? "checkmark.circle.fill" : "lock.shield")
                        .foregroundStyle(auth.isSignedIn ? Color.green : Color.accentColor)
                    Text(statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(white: 0.10))

                YouTubeLoginWebView(
                    onCookiesCaptured: { cookies in
                        auth.saveSession(cookies: cookies)
                        if auth.isSignedIn {
                            statusText = "Connected! Closing..."
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                                dismiss()
                            }
                        }
                    },
                    onURLChanged: { urlStr in
                        if urlStr.contains("music.youtube.com") {
                            statusText = "Checking YouTube Music session..."
                        }
                    }
                )
            }
            .navigationTitle("YouTube Music Login")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

struct YouTubeLoginWebView: UIViewRepresentable {
    let onCookiesCaptured: ([HTTPCookie]) -> Void
    let onURLChanged: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookiesCaptured: onCookiesCaptured, onURLChanged: onURLChanged)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
        if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&passive=true&continue=https%3A%2F%2Fmusic.youtube.com%2F") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookiesCaptured: ([HTTPCookie]) -> Void
        let onURLChanged: (String) -> Void

        init(onCookiesCaptured: @escaping ([HTTPCookie]) -> Void, onURLChanged: @escaping (String) -> Void) {
            self.onCookiesCaptured = onCookiesCaptured
            self.onURLChanged = onURLChanged
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let currentURL = webView.url?.absoluteString ?? ""
            onURLChanged(currentURL)
            if currentURL.contains("music.youtube.com") || currentURL.contains("youtube.com") {
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                    Task { @MainActor in
                        self.onCookiesCaptured(cookies)
                    }
                }
            }
        }
    }
}
