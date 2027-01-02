import Foundation
import WebKit
import SwiftUI

/// Manages the user's own JioSaavn session cookies and Pro/Premium entitlement
/// captured via the in-app WKWebView login flow. Never hard-codes tokens or logs secrets.
@MainActor
final class JioSaavnAuthManager: ObservableObject {
    static let shared = JioSaavnAuthManager()

    enum EntitlementState: String {
        case signedOut
        case pro
        case free
        case expired
        case unknown
    }

    @Published var isSignedIn: Bool = false
    @Published var isPro: Bool = false
    @Published var entitlementState: EntitlementState = .signedOut
    @Published var accountLabel: String = "Not Signed In"
    @Published var isRefreshingEntitlement: Bool = false

    private static let cookieKey = "sonora_saavn_cookie_header_v1"
    private static let accountKey = "sonora_saavn_account_label_v1"
    private static let isProKey = "sonora_saavn_is_pro_v1"
    private static let entitlementStateKey = "sonora_saavn_entitlement_state_v1"
    private static let lastCheckKey = "sonora_saavn_last_entitlement_check_v1"
    private static let authGenKey = "sonora_saavn_auth_generation_v1"

    private static let entitlementTTL: TimeInterval = 30 * 60 // 30 minutes
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 10
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()

    private var refreshTask: Task<Void, Never>?

    private init() {
        let defaults = UserDefaults.standard
        if let cookie = defaults.string(forKey: Self.cookieKey), !cookie.isEmpty {
            isSignedIn = true
            isPro = defaults.bool(forKey: Self.isProKey)
            if let raw = defaults.string(forKey: Self.entitlementStateKey),
               let parsed = EntitlementState(rawValue: raw) {
                entitlementState = parsed
            } else {
                entitlementState = isPro ? .pro : .unknown
            }
            accountLabel = defaults.string(forKey: Self.accountKey) ?? (isPro ? "JioSaavn Pro" : "Signed in to JioSaavn")
            AppLogger.shared.log(.auth, "Restored saved JioSaavn session (entitlement=\(entitlementState.rawValue))")
        }
    }

    // MARK: - Thread-Safe Accessors (Safe from background stream/download tasks)

    nonisolated var cookieHeader: String? {
        let raw = UserDefaults.standard.string(forKey: Self.cookieKey)
        return (raw?.isEmpty == false) ? raw : nil
    }

    nonisolated var hasSessionCookie: Bool {
        cookieHeader != nil
    }

    nonisolated var isProCached: Bool {
        UserDefaults.standard.bool(forKey: Self.isProKey)
    }

    nonisolated var authGeneration: Int {
        UserDefaults.standard.integer(forKey: Self.authGenKey)
    }

    nonisolated var isEntitlementStale: Bool {
        guard hasSessionCookie else { return false }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        guard last > 0 else { return true }
        let rawState = UserDefaults.standard.string(forKey: Self.entitlementStateKey) ?? ""
        if rawState == EntitlementState.unknown.rawValue || rawState.isEmpty {
            return true
        }
        return Date().timeIntervalSince1970 - last > Self.entitlementTTL
    }

    nonisolated func authenticatedHeaders(referer: String = "https://www.jiosaavn.com/") -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": Self.userAgent,
            "Referer": referer,
            "Origin": "https://www.jiosaavn.com"
        ]
        if let cookie = cookieHeader {
            headers["Cookie"] = cookie
        }
        return headers
    }

    // MARK: - Entitlement Verification & Refresh

    /// Ensures the saved JioSaavn session & Pro/Premium entitlement are freshly verified before selecting quality.
    func refreshEntitlementIfNeeded(force: Bool = false) async {
        guard hasSessionCookie else { return }
        if !force && !isEntitlementStale { return }

        if let existing = refreshTask {
            await existing.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isRefreshingEntitlement = true
            defer {
                self.isRefreshingEntitlement = false
                self.refreshTask = nil
            }
            await self.performEntitlementCheck()
        }
        refreshTask = task
        await task.value
    }

    private func performEntitlementCheck() async {
        guard let cookie = cookieHeader, !cookie.isEmpty else {
            applyEntitlementResult(isPro: false, state: .signedOut, displayName: nil)
            return
        }

        guard let url = URL(string: "https://www.jiosaavn.com/api.php?__call=user.getDetails&_format=json&_marker=0&api_version=4&ctx=web6dot0") else {
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 5
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.jiosaavn.com/", forHTTPHeaderField: "Referer")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if code == 401 || code == 403 {
                AppLogger.shared.log(.auth, "JioSaavn session expired (HTTP \(code))")
                applyEntitlementResult(isPro: false, state: .expired, displayName: nil)
                return
            }
            guard code == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                AppLogger.shared.log(.warn, "JioSaavn entitlement check returned HTTP \(code); keeping cached status")
                return
            }

            let parsed = Self.parseUserDetails(root)
            if !parsed.isLoggedIn {
                AppLogger.shared.log(.auth, "JioSaavn session no longer authenticated; marking expired")
                applyEntitlementResult(isPro: false, state: .expired, displayName: nil)
            } else if parsed.isPro {
                AppLogger.shared.log(.auth, "JioSaavn Pro entitlement verified (320 kbps authorized)")
                applyEntitlementResult(isPro: true, state: .pro, displayName: parsed.displayName)
            } else {
                AppLogger.shared.log(.auth, "JioSaavn session verified (Free tier)")
                applyEntitlementResult(isPro: false, state: .free, displayName: parsed.displayName)
            }
        } catch {
            AppLogger.shared.log(.warn, "JioSaavn entitlement refresh skipped: \(error.localizedDescription)")
        }
    }

    private func applyEntitlementResult(isPro newPro: Bool, state newState: EntitlementState, displayName: String?) {
        let defaults = UserDefaults.standard
        let oldPro = defaults.bool(forKey: Self.isProKey)
        let oldState = defaults.string(forKey: Self.entitlementStateKey) ?? ""

        defaults.set(newPro, forKey: Self.isProKey)
        defaults.set(newState.rawValue, forKey: Self.entitlementStateKey)
        defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)

        let label: String
        switch newState {
        case .pro:
            label = displayName.map { "JioSaavn Pro · \($0)" } ?? "JioSaavn Pro (320 kbps)"
        case .free:
            label = displayName.map { "JioSaavn · \($0)" } ?? "Signed in to JioSaavn"
        case .expired:
            label = "JioSaavn Session Expired"
        case .signedOut:
            label = "Not Signed In"
        case .unknown:
            label = "Signed in to JioSaavn"
        }
        defaults.set(label, forKey: Self.accountKey)

        self.isPro = newPro
        self.entitlementState = newState
        self.accountLabel = label

        if oldPro != newPro || oldState != newState.rawValue {
            bumpAuthGenerationAndPurgeCaches(reason: "entitlement changed (\(oldState)->\(newState.rawValue))")
        }
    }

    // MARK: - Session Capture & Sign Out

    func saveSession(cookies: [HTTPCookie]) {
        let saavnCookies = cookies.filter {
            let d = $0.domain.lowercased()
            return d.contains("jiosaavn.com") || d.contains("saavn.com")
        }
        guard !saavnCookies.isEmpty else { return }

        // Require at least one auth/session cookie (avoid capturing anonymous landing cookies)
        let authCookieNames: Set<String> = [
            "B", "AT", "I", "L", "CT", "SID", "DL", "jiosaavn_auth", "saavn_user", "uid", "user_id"
        ]
        let hasAuthMarker = saavnCookies.contains { c in
            let name = c.name
            return (authCookieNames.contains(name) || name.lowercased().contains("auth") || name.lowercased().contains("session"))
                && !c.value.isEmpty
        }
        guard hasAuthMarker else { return }

        var map: [String: String] = [:]
        for c in saavnCookies {
            if c.domain.lowercased().contains("jiosaavn.com") || map[c.name] == nil {
                map[c.name] = c.value
            }
        }
        guard !map.isEmpty else { return }

        let header = map.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: Self.cookieKey)

        defaults.set(header, forKey: Self.cookieKey)
        defaults.set("Signed in to JioSaavn", forKey: Self.accountKey)
        defaults.set(EntitlementState.unknown.rawValue, forKey: Self.entitlementStateKey)
        defaults.removeObject(forKey: Self.lastCheckKey)

        isSignedIn = true
        entitlementState = .unknown
        accountLabel = "Verifying JioSaavn account..."

        if previous != header {
            bumpAuthGenerationAndPurgeCaches(reason: "JioSaavn login")
        }
        AppLogger.shared.log(.auth, "Captured JioSaavn session (\(map.count) cookies)")

        Task { @MainActor [weak self] in
            await self?.refreshEntitlementIfNeeded(force: true)
        }
    }

    func signOut() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.cookieKey)
        defaults.removeObject(forKey: Self.accountKey)
        defaults.removeObject(forKey: Self.isProKey)
        defaults.removeObject(forKey: Self.entitlementStateKey)
        defaults.removeObject(forKey: Self.lastCheckKey)

        isSignedIn = false
        isPro = false
        entitlementState = .signedOut
        accountLabel = "Not Signed In"

        bumpAuthGenerationAndPurgeCaches(reason: "JioSaavn sign-out")

        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let saavnRecords = records.filter {
                $0.displayName.lowercased().contains("saavn")
            }
            if !saavnRecords.isEmpty {
                store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: saavnRecords) {}
            }
        }
        AppLogger.shared.log(.auth, "Signed out of JioSaavn")
    }

    private func bumpAuthGenerationAndPurgeCaches(reason: String) {
        let defaults = UserDefaults.standard
        let nextGen = defaults.integer(forKey: Self.authGenKey) + 1
        defaults.set(nextGen, forKey: Self.authGenKey)
        JioSaavnService.shared.clearStreamCache()
        YouTubeMusicService.shared.invalidateTempStreamCache(reason: reason)
    }

    // MARK: - Defensive Response Parsing

    private nonisolated static func parseUserDetails(_ root: [String: Any]) -> (isLoggedIn: Bool, isPro: Bool, displayName: String?) {
        let dataNode = (root["data"] as? [String: Any]) ?? root
        let userNode = (dataNode["user"] as? [String: Any]) ?? dataNode

        if let status = (root["status"] as? String)?.lowercased(), status == "failure" || status == "error" {
            return (false, false, nil)
        }
        if let loggedIn = parseBool(dataNode["logged_in"]) ?? parseBool(root["logged_in"]), !loggedIn {
            return (false, false, nil)
        }

        let uid = (userNode["uid"] as? String)
            ?? (dataNode["uid"] as? String)
            ?? (userNode["id"] as? String)
            ?? ""
        let email = (userNode["email"] as? String) ?? (dataNode["email"] as? String) ?? ""
        let nameParts = [
            (userNode["firstname"] as? String) ?? (dataNode["firstname"] as? String) ?? "",
            (userNode["lastname"] as? String) ?? (dataNode["lastname"] as? String) ?? ""
        ].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let displayName = nameParts.isEmpty ? (email.isEmpty ? nil : email) : nameParts.joined(separator: " ")

        let isLoggedIn = !uid.isEmpty || !email.isEmpty || displayName != nil
        guard isLoggedIn else {
            return (false, false, nil)
        }

        // Check JioSaavn Pro / Plus / Premium status fields
        var pro = false
        if let proFlag = parseBool(userNode["is_pro"]) ?? parseBool(dataNode["is_pro"]) ?? parseBool(userNode["pro"]) ?? parseBool(dataNode["pro"]) {
            pro = pro || proFlag
        }

        if let proStatus = (dataNode["prostatus"] as? [String: Any]) ?? (userNode["prostatus"] as? [String: Any]) {
            let typeStr = ((proStatus["type"] as? String) ?? (proStatus["status"] as? String) ?? "").lowercased()
            if typeStr == "pro" || typeStr == "active" || typeStr == "plus" || typeStr == "premium" || typeStr == "trial" {
                pro = true
            }
            if let expRaw = proStatus["expiration_timestamp"] {
                let expSec: Double?
                if let n = expRaw as? NSNumber {
                    expSec = n.doubleValue
                } else if let s = expRaw as? String {
                    expSec = Double(s)
                } else {
                    expSec = nil
                }
                if let exp = expSec, exp > Date().timeIntervalSince1970 {
                    pro = true
                }
            }
        }

        if let subStr = ((dataNode["subscription_status"] as? String) ?? (userNode["subscription_status"] as? String))?.lowercased(),
           subStr == "pro" || subStr == "active" || subStr == "premium" {
            pro = true
        }

        return (true, pro, displayName)
    }

    private nonisolated static func parseBool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.intValue != 0 }
        if let s = value as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }
}

struct JioSaavnLoginSheet: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var auth = JioSaavnAuthManager.shared
    @State private var statusText: String = "Sign in to your JioSaavn account"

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

                JioSaavnLoginWebView(
                    onCookiesCaptured: { cookies in
                        auth.saveSession(cookies: cookies)
                        if auth.isSignedIn {
                            statusText = "Connected! Verifying JioSaavn Pro..."
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                dismiss()
                            }
                        }
                    },
                    onURLChanged: { urlStr in
                        if urlStr.lowercased().contains("jiosaavn.com") {
                            statusText = auth.isSignedIn ? "Connected! Verifying JioSaavn Pro..." : "Sign in to capture your JioSaavn session"
                        }
                    }
                )
            }
            .navigationTitle("JioSaavn Login")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

struct JioSaavnLoginWebView: UIViewRepresentable {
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
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
        if let url = URL(string: "https://www.jiosaavn.com/login") {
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
            if currentURL.lowercased().contains("jiosaavn.com") || currentURL.lowercased().contains("saavn.com") {
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                    Task { @MainActor in
                        self.onCookiesCaptured(cookies)
                    }
                }
            }
        }
    }
}
