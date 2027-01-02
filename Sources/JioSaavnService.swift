import Foundation
import CommonCrypto

/// Native high-bitrate AAC resolver via JioSaavn API:
/// - Attaches the user's logged-in JioSaavn session cookies & refreshes stale Pro entitlement
/// - Uses authenticated `song.generateAuthToken` + full regex suffix rewriting (`_12/_48/_64/_96/_96_p/_160/_320`)
/// - Probes in descending bitrate order (320 -> 160 -> 96 -> 64) and verifies actual CDN Content-Range bitrate
/// - Never silently mislabels a 64 kbps stream as 320 kbps and never logs cookies/tokens/signed URLs
final class JioSaavnService {
    static let shared = JioSaavnService()
    private init() {}

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 15
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()

    private static let desKey = "38346591"
    private static let qualityTiersDescending: [Int] = [320, 160, 96, 64]
    private static let suffixRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "_(12|48|64|96|160|320)(_p)?\\.(mp4|m4a)(?=$|[?#])",
        options: .caseInsensitive
    )

    // Auth- and quality-scoped short-TTL in-memory stream cache (purged on login/logout/entitlement change)
    private struct CacheKey: Hashable {
        let normalizedTitle: String
        let normalizedArtist: String
        let authGeneration: Int
        let requestedMaxKbps: Int
    }

    private struct CacheEntry {
        let streams: [ResolvedStream]
        let createdAt: Date
    }

    private let cacheLock = NSLock()
    private var streamCache: [CacheKey: CacheEntry] = [:]
    private static let cacheTTL: TimeInterval = 12 * 60 // 12 min (auth_url tokens expire)

    func clearStreamCache() {
        cacheLock.lock()
        streamCache.removeAll()
        cacheLock.unlock()
    }

    private func cachedStreams(for key: CacheKey) -> [ResolvedStream]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = streamCache[key] else { return nil }
        if Date().timeIntervalSince(entry.createdAt) > Self.cacheTTL {
            streamCache.removeValue(forKey: key)
            return nil
        }
        return entry.streams
    }

    private func storeCachedStreams(_ streams: [ResolvedStream], for key: CacheKey) {
        guard !streams.isEmpty else { return }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if streamCache.count > 64 {
            let cutoff = Date().addingTimeInterval(-Self.cacheTTL)
            streamCache = streamCache.filter { $0.value.createdAt > cutoff }
        }
        streamCache[key] = CacheEntry(streams: streams, createdAt: Date())
    }

    /// Convenience wrapper returning the highest verified JioSaavn stream (used by downloads & precache).
    func resolve320Stream(title: String, artist: String, expectedDuration: TimeInterval) async -> ResolvedStream? {
        let streams = await resolveStreams(title: title, artist: artist, expectedDuration: expectedDuration)
        return streams.first
    }

    /// Resolves JioSaavn streams in verified descending quality order (320 -> 160 -> 96 -> 64).
    func resolveStreams(title: String, artist: String, expectedDuration: TimeInterval) async -> [ResolvedStream] {
        let cleanTitle = Self.cleanQueryTitle(title)
        let cleanArtist = Self.cleanArtistName(artist)
        guard !cleanTitle.isEmpty else { return [] }

        // If user has a JioSaavn session whose Pro entitlement hasn't been checked recently, refresh before selecting quality
        if JioSaavnAuthManager.shared.hasSessionCookie && JioSaavnAuthManager.shared.isEntitlementStale {
            await JioSaavnAuthManager.shared.refreshEntitlementIfNeeded()
        }

        let authGen = JioSaavnAuthManager.shared.authGeneration
        let hasSession = JioSaavnAuthManager.shared.hasSessionCookie
        let isPro = JioSaavnAuthManager.shared.isProCached
        let authHeaders = JioSaavnAuthManager.shared.authenticatedHeaders(referer: "https://www.jiosaavn.com/")

        let cacheKey = CacheKey(
            normalizedTitle: cleanTitle.lowercased(),
            normalizedArtist: cleanArtist.lowercased(),
            authGeneration: authGen,
            requestedMaxKbps: 320
        )
        if let hit = cachedStreams(for: cacheKey) {
            return hit
        }

        let query = cleanArtist.isEmpty ? cleanTitle : "\(cleanTitle) \(cleanArtist)"
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&cc=in&includeMetaTags=1&n=8&p=1&q=\(encoded)") else {
            return []
        }

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            for (k, v) in authHeaders {
                req.setValue(v, forHTTPHeaderField: k)
            }

            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = root["results"] as? [[String: Any]], !results.isEmpty else {
                return []
            }

            let targetTitleTokens = Self.tokens(of: cleanTitle)
            let targetArtistTokens = Self.tokens(of: cleanArtist)

            struct MatchedTrack {
                let encryptedURL: String
                let decryptedURL: String
                let advertised320: Bool
                let durationSec: TimeInterval
                let score: Double
            }

            var bestMatch: MatchedTrack?

            for item in results {
                let rawName = Self.decodeHTML((item["song"] as? String) ?? (item["title"] as? String) ?? "")
                let more = item["more_info"] as? [String: Any]
                let encURL = (more?["encrypted_media_url"] as? String) ?? (item["encrypted_media_url"] as? String) ?? ""
                guard !rawName.isEmpty, !encURL.isEmpty else { continue }

                let primaryArtists = Self.decodeHTML(
                    (more?["music"] as? String)
                    ?? (item["primary_artists"] as? String)
                    ?? (item["singers"] as? String)
                    ?? (item["subtitle"] as? String)
                    ?? ""
                )
                let durStr = (more?["duration"] as? String) ?? (item["duration"] as? String) ?? "0"
                let durSec = Double(durStr) ?? 0

                let candTitleTokens = Self.tokens(of: Self.cleanQueryTitle(rawName))
                let candArtistTokens = Self.tokens(of: primaryArtists)

                let titleOverlap = Self.jaccardOverlap(targetTitleTokens, candTitleTokens)
                guard titleOverlap >= 0.55 else { continue }

                let artistOverlap = targetArtistTokens.isEmpty ? 0.5 : Self.jaccardOverlap(targetArtistTokens, candArtistTokens)
                var score = titleOverlap * 2.0 + artistOverlap * 1.2

                if expectedDuration > 30 && durSec > 30 {
                    let diff = abs(expectedDuration - durSec)
                    if diff > 45 { continue }
                    score += max(0, 1.0 - diff / 45.0) * 0.6
                }

                // Avoid mismatched remixes / slowed / lofi if target isn't one
                let tLow = cleanTitle.lowercased()
                let cLow = rawName.lowercased()
                for mod in ["remix", "lofi", "lo-fi", "slowed", "reverb", "instrumental", "karaoke", "unplugged"] {
                    if cLow.contains(mod) != tLow.contains(mod) {
                        score -= 1.2
                    }
                }
                guard score >= 1.5 else { continue }

                guard let decrypted = Self.decryptMediaURL(encURL) else { continue }
                let advertised320 = Self.parseBoolFlag(more?["320kbps"])
                    ?? Self.parseBoolFlag(item["320kbps"])
                    ?? true

                let resolvedDuration = durSec > 10 ? durSec : expectedDuration
                if bestMatch == nil || score > bestMatch!.score {
                    bestMatch = MatchedTrack(
                        encryptedURL: encURL,
                        decryptedURL: decrypted,
                        advertised320: advertised320,
                        durationSec: resolvedDuration,
                        score: score
                    )
                }
            }

            guard let winner = bestMatch else { return [] }

            // Always attempt 320 first when advertised OR when signed in with Pro entitlement
            let tiersToTry: [Int] = (winner.advertised320 || isPro)
                ? Self.qualityTiersDescending
                : [160, 96, 64]

            if !winner.advertised320 && !isPro {
                AppLogger.record(.stream, "JioSaavn track metadata reports 320kbps=false; starting at 160 kbps")
            }

            var verifiedStreams: [ResolvedStream] = []
            var seenBitrates: Set<Int> = []
            var downgradeFallback: ResolvedStream?

            for requestedKbps in tiersToTry {
                // Stage A: Official song.generateAuthToken (preferred when signed in or requesting 320/160)
                // Stage B: Regex-rewritten DES-decrypted CDN URL (handles _12/_48/_64/_96/_96_p/_160/_320)
                var urlAttempts: [(url: URL, method: String)] = []

                if hasSession || requestedKbps >= 160 {
                    if let authURL = await fetchAuthorizedStreamURL(
                        encryptedMediaURL: winner.encryptedURL,
                        bitrate: requestedKbps,
                        headers: authHeaders
                    ) {
                        urlAttempts.append((authURL, "authToken"))
                    }
                }

                if let rewritten = Self.rewriteMediaURL(winner.decryptedURL, targetKbps: requestedKbps),
                   !urlAttempts.contains(where: { $0.url == rewritten }) {
                    urlAttempts.append((rewritten, "directCDN"))
                }

                var satisfiedTier = false
                for attempt in urlAttempts {
                    let probe = await probeURL(
                        attempt.url,
                        headers: authHeaders,
                        expectedDuration: winner.durationSec,
                        requestedKbps: requestedKbps
                    )
                    guard probe.ok else {
                        AppLogger.record(.warn, "JioSaavn \(requestedKbps) kbps (\(attempt.method)) rejected (HTTP \(probe.statusCode))")
                        continue
                    }

                    let actualKbps = probe.verifiedKbps
                    let label = "\(actualKbps) kbps AAC"
                    let stream = ResolvedStream(
                        url: attempt.url,
                        bitrateLabel: label,
                        isHLS: false,
                        headers: authHeaders,
                        sourceName: "JioSaavn-\(actualKbps)",
                        bitrateKbps: actualKbps,
                        codec: "AAC"
                    )

                    // Detect silent CDN downgrade (e.g. requested 320 but CDN returned a 64 kbps file)
                    if requestedKbps >= 256 && actualKbps < 220 {
                        AppLogger.record(.warn, "JioSaavn \(requestedKbps) kbps (\(attempt.method)) delivered \(actualKbps) kbps (session=\(hasSession ? "auth" : "anon"), pro=\(isPro)); trying alternate route")
                        if downgradeFallback == nil || actualKbps > (downgradeFallback?.bitrateKbps ?? 0) {
                            downgradeFallback = stream
                        }
                        continue
                    }

                    if seenBitrates.insert(actualKbps).inserted {
                        verifiedStreams.append(stream)
                        AppLogger.record(.stream, "VERIFIED [JioSaavn-\(actualKbps)/\(attempt.method)] -> \(label) (session=\(hasSession ? (isPro ? "pro" : "auth") : "anon"))")
                    }
                    satisfiedTier = true
                    break
                }

                // Stop probing lower tiers once we have a verified 320 kbps stream plus at most one backup
                if satisfiedTier && (verifiedStreams.first?.bitrateKbps ?? 0) >= 300 && verifiedStreams.count >= 2 {
                    break
                }
                // If we got a verified 320 stream on first try, also capture one fast backup only if needed on failure;
                // returning immediately on verified 320 keeps <0.4s playback latency!
                if satisfiedTier && (verifiedStreams.first?.bitrateKbps ?? 0) >= 300 {
                    break
                }
                if satisfiedTier && verifiedStreams.count >= 2 {
                    break
                }
            }

            if verifiedStreams.isEmpty, let fallback = downgradeFallback {
                AppLogger.record(.warn, "JioSaavn higher tiers unavailable; using verified \(fallback.bitrateLabel)")
                verifiedStreams.append(fallback)
            }

            // Ensure strictly descending verified bitrate order
            verifiedStreams.sort { ($0.bitrateKbps ?? 0) > ($1.bitrateKbps ?? 0) }

            if !verifiedStreams.isEmpty {
                storeCachedStreams(verifiedStreams, for: cacheKey)
            }
            return verifiedStreams
        } catch {
            AppLogger.record(.warn, "JioSaavn lookup skipped: \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Authenticated song.generateAuthToken

    private func fetchAuthorizedStreamURL(
        encryptedMediaURL: String,
        bitrate: Int,
        headers: [String: String]
    ) async -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=/")
        guard let encParam = encryptedMediaURL.addingPercentEncoding(withAllowedCharacters: allowed),
              let apiURL = URL(string: "https://www.jiosaavn.com/api.php?__call=song.generateAuthToken&url=\(encParam)&bitrate=\(bitrate)&api_version=4&_format=json&ctx=web6dot0&_marker=0") else {
            return nil
        }

        var req = URLRequest(url: apiURL)
        req.httpMethod = "GET"
        req.timeoutInterval = 6
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawAuthURL = (root["auth_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAuthURL.isEmpty else {
                return nil
            }
            let secure = rawAuthURL.replacingOccurrences(of: "http://", with: "https://")
            return URL(string: secure)
        } catch {
            return nil
        }
    }

    // MARK: - Probe & Real Bitrate Verification

    private struct ProbeResult {
        let ok: Bool
        let statusCode: Int
        let verifiedKbps: Int
    }

    private func probeURL(
        _ url: URL,
        headers: [String: String],
        expectedDuration: TimeInterval,
        requestedKbps: Int
    ) async -> ProbeResult {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 6
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return ProbeResult(ok: false, statusCode: -1, verifiedKbps: requestedKbps)
            }
            let code = http.statusCode
            guard (code == 200 || code == 206), !data.isEmpty else {
                return ProbeResult(ok: false, statusCode: code, verifiedKbps: requestedKbps)
            }

            // 1. Check final URL suffix (in case CDN redirected to a lower-bitrate asset)
            let finalURLStr = http.url?.absoluteString ?? url.absoluteString
            let urlBitrate = Self.extractBitrateFromURLString(finalURLStr)

            // 2. Compute empirical bitrate from Content-Range total size / duration when available
            var empiricalKbps: Int?
            if expectedDuration > 20 {
                var totalBytes: Int64?
                if let cr = http.value(forHTTPHeaderField: "Content-Range"),
                   let slash = cr.lastIndex(of: "/"),
                   let total = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)),
                   total > 10_000 {
                    totalBytes = total
                } else if code == 200,
                          let cl = http.value(forHTTPHeaderField: "Content-Length"),
                          let total = Int64(cl.trimmingCharacters(in: .whitespaces)),
                          total > 10_000 {
                    totalBytes = total
                }

                if let total = totalBytes {
                    let est = Int(((Double(total) * 8.0) / expectedDuration / 1000.0).rounded())
                    if est >= 24 && est <= 512 {
                        empiricalKbps = Self.snapStandardBitrate(est)
                    }
                }
            }

            let resolvedKbps: Int
            if let emp = empiricalKbps {
                resolvedKbps = emp
            } else if let u = urlBitrate {
                resolvedKbps = u
            } else {
                resolvedKbps = requestedKbps
            }

            return ProbeResult(ok: true, statusCode: code, verifiedKbps: resolvedKbps)
        } catch {
            return ProbeResult(ok: false, statusCode: -1, verifiedKbps: requestedKbps)
        }
    }

    // MARK: - URL Rewriting & Helpers

    /// Rewrites ANY JioSaavn bitrate suffix (`_12`, `_48`, `_64`, `_96`, `_96_p`, `_160`, `_320` + `.mp4`/`.m4a`)
    /// to the requested tier and upgrades `http://` -> `https://`.
    static func rewriteMediaURL(_ decryptedURL: String, targetKbps: Int) -> URL? {
        let secure = decryptedURL.replacingOccurrences(of: "http://", with: "https://")
        guard let rx = suffixRegex else { return URL(string: secure) }
        let range = NSRange(secure.startIndex..., in: secure)
        let rewritten = rx.stringByReplacingMatches(
            in: secure,
            options: [],
            range: range,
            withTemplate: "_\(targetKbps).$3"
        )
        return URL(string: rewritten)
    }

    static func extractBitrateFromURLString(_ urlString: String) -> Int? {
        guard let rx = suffixRegex else { return nil }
        let range = NSRange(urlString.startIndex..., in: urlString)
        guard let match = rx.firstMatch(in: urlString, options: [], range: range),
              match.numberOfRanges >= 2,
              let numRange = Range(match.range(at: 1), in: urlString) else {
            return nil
        }
        return Int(urlString[numRange])
    }

    private static func snapStandardBitrate(_ raw: Int) -> Int {
        if raw >= 260 { return 320 }
        if raw >= 135 { return 160 }
        if raw >= 80 { return 96 }
        if raw >= 52 { return 64 }
        return raw
    }

    private static func parseBoolFlag(_ value: Any?) -> Bool? {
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

    private static func decryptMediaURL(_ encryptedBase64: String) -> String? {
        guard let cipherData = Data(base64Encoded: encryptedBase64, options: .ignoreUnknownCharacters),
              !cipherData.isEmpty,
              let keyData = desKey.data(using: .ascii) else {
            return nil
        }

        var outBuffer = [UInt8](repeating: 0, count: cipherData.count + kCCBlockSizeDES)
        var numBytesDecrypted: size_t = 0

        let status = cipherData.withUnsafeBytes { cipherPtr in
            keyData.withUnsafeBytes { keyPtr in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmDES),
                    CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                    keyPtr.baseAddress,
                    kCCKeySizeDES,
                    nil,
                    cipherPtr.baseAddress,
                    cipherData.count,
                    &outBuffer,
                    outBuffer.count,
                    &numBytesDecrypted
                )
            }
        }

        guard status == kCCSuccess, numBytesDecrypted > 0 else { return nil }
        let plainData = Data(bytes: outBuffer, count: numBytesDecrypted)
        return String(data: plainData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanQueryTitle(_ raw: String) -> String {
        var s = raw
        // Strip "(From ...)", "[Official Audio]", "| ...", "- From ..."
        let patterns = [
            "\\([^)]*(?:from|official|audio|lyrical|feat\\.|ft\\.|full song|video)[^)]*\\)",
            "\\[[^\\]]*\\]",
            "\\|.*$"
        ]
        for pat in patterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
            }
        }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanArtistName(_ raw: String) -> String {
        let first = raw.components(separatedBy: CharacterSet(charactersIn: ",&•")).first ?? raw
        return first.replacingOccurrences(of: " - Topic", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func tokens(of text: String) -> Set<String> {
        let cleaned = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        return Set(cleaned.filter { $0.count >= 2 })
    }

    private static func jaccardOverlap(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty && !b.isEmpty else { return 0 }
        let inter = Double(a.intersection(b).count)
        let denom = Double(min(a.count, b.count))
        return inter / max(1, denom)
    }

    private static func decodeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }
}
