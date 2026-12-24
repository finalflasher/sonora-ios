import Foundation

final class YouTubeMusicService {
    static let shared = YouTubeMusicService()
    private init() {}

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 28
        return URLSession(configuration: config)
    }()

    private var cachedVisitorData: String?

    private let aiSlopKeywords: [String] = [
        "ai cover", "ai voice", "ai generated", "ai song", "ai version",
        "voice clone", "suno ai", "udio", "rvc cover", "(ai)", "[ai]"
    ]

    func isLikelyAICover(_ track: Track) -> Bool {
        let combined = "\(track.title) \(track.artist)".lowercased()
        return aiSlopKeywords.contains { combined.contains($0) }
    }

    private func attachAuthIfAvailable(to req: inout URLRequest, origin: String = "https://music.youtube.com") {
        if let cookie = YouTubeAuthManager.shared.cookieHeader, !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
            if let auth = YouTubeAuthManager.shared.sapisidHashHeader(origin: origin) {
                req.setValue(auth, forHTTPHeaderField: "Authorization")
                req.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
                req.setValue(origin, forHTTPHeaderField: "X-Origin")
            }
        }
    }

    private func ensureVisitorData() async -> String? {
        if let cached = cachedVisitorData, !cached.isEmpty { return cached }
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false") else { return nil }
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "hl": "en",
                    "gl": "IN"
                ]
            ]
        ]
        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("20.10.4", forHTTPHeaderField: "X-YouTube-Client-Version")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await session.data(for: req)
            if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let respCtx = root["responseContext"] as? [String: Any],
               let vd = respCtx["visitorData"] as? String {
                cachedVisitorData = vd
                AppLogger.record(.net, "Fetched fresh visitorData (\(vd.prefix(12))...)")
                return vd
            }
        } catch {
            AppLogger.record(.warn, "visitor_id fetch failed: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - Search (YouTube Music WEB_REMIX InnerTube)
    func search(query: String, filter: SearchFilter = .songs, filterAI: Bool = true) async -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let directID = extractYouTubeID(from: trimmed) {
            AppLogger.record(.net, "Direct YouTube URL detected: \(directID)")
            if let track = await fetchTrackMetadata(videoID: directID) {
                return [track]
            }
        }

        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false") else {
            return []
        }

        var body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20241120.01.00",
                    "hl": "en",
                    "gl": "IN"
                ]
            ],
            "query": trimmed
        ]

        switch filter {
        case .songs:
            body["params"] = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
        case .videos:
            body["params"] = "EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D"
        case .all:
            break
        }

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
            req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("1.20241120.01.00", forHTTPHeaderField: "X-YouTube-Client-Version")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            attachAuthIfAvailable(to: &req)
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, _) = try await session.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data)
            var tracks = parseTracksRecursively(from: json)

            var seen = Set<String>()
            tracks = tracks.filter { t in
                guard !seen.contains(t.id) else { return false }
                seen.insert(t.id)
                return !filterAI || !isLikelyAICover(t)
            }
            AppLogger.record(.net, "Search '\(trimmed)' -> \(tracks.count) tracks")
            return tracks
        } catch {
            AppLogger.record(.error, "Search failed: \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Signed-In Liked Music (VLLM)
    func fetchLikedMusic() async -> [Track] {
        guard YouTubeAuthManager.shared.cookieHeader != nil,
              let url = URL(string: "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false") else {
            return []
        }

        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20241120.01.00",
                    "hl": "en",
                    "gl": "IN"
                ]
            ],
            "browseId": "VLLM"
        ]

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("1.20241120.01.00", forHTTPHeaderField: "X-YouTube-Client-Version")
            attachAuthIfAvailable(to: &req)
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, _) = try await session.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data)
            let tracks = parseTracksRecursively(from: json)
            AppLogger.record(.auth, "Fetched \(tracks.count) YT Music Liked Songs")
            return tracks
        } catch {
            AppLogger.record(.warn, "Liked Music fetch error: \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Home Discovery Sections
    func fetchHomeSections(filterAI: Bool = true) async -> [HomeSection] {
        let queries: [(title: String, subtitle: String, query: String)] = [
            ("Top Picks for You", "Trending in India", "Top Bollywood Hindi hits 2025 2026"),
            ("Punjabi Essentials", "Fresh Beats", "Latest Punjabi hits Karan Aujla Diljit AP Dhillon"),
            ("Global Pop & Chill", "Curated Mix", "Global top songs pop hits"),
            ("Late Night Lo-Fi", "Focus & Relax", "Hindi Lofi chill beats")
        ]

        return await withTaskGroup(of: (Int, HomeSection?).self) { group in
            for (idx, q) in queries.enumerated() {
                group.addTask {
                    let results = await self.search(query: q.query, filter: .songs, filterAI: filterAI)
                    guard !results.isEmpty else { return (idx, nil) }
                    return (idx, HomeSection(title: q.title, subtitle: q.subtitle, tracks: Array(results.prefix(12))))
                }
            }

            var ordered: [(Int, HomeSection)] = []
            for await (idx, sec) in group {
                if let sec { ordered.append((idx, sec)) }
            }
            return ordered.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    // MARK: - Autoplay / Radio Queue (RDAMVM<videoId>)
    func fetchRadioQueue(seedVideoID: String, filterAI: Bool = true) async -> [Track] {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/next?prettyPrint=false") else {
            return []
        }

        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20241120.01.00",
                    "hl": "en",
                    "gl": "IN"
                ]
            ],
            "videoId": seedVideoID,
            "playlistId": "RDAMVM\(seedVideoID)",
            "isAudioOnly": true
        ]

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("1.20241120.01.00", forHTTPHeaderField: "X-YouTube-Client-Version")
            attachAuthIfAvailable(to: &req)
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, _) = try await session.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data)
            var tracks = parsePlaylistPanelTracks(from: json)
            var seen = Set<String>([seedVideoID])
            tracks = tracks.filter { t in
                guard !seen.contains(t.id) else { return false }
                seen.insert(t.id)
                return !filterAI || !isLikelyAICover(t)
            }
            AppLogger.record(.net, "Radio queue for \(seedVideoID) -> \(tracks.count) tracks")
            return tracks
        } catch {
            AppLogger.record(.warn, "Radio queue error: \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Single Track Metadata Lookup
    func fetchTrackMetadata(videoID: String) async -> Track? {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else { return nil }
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "hl": "en",
                    "gl": "IN"
                ]
            ],
            "videoId": videoID
        ]
        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("20.10.4", forHTTPHeaderField: "X-YouTube-Client-Version")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await session.data(for: req)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let details = root["videoDetails"] as? [String: Any] else { return nil }
            let title = details["title"] as? String ?? "Unknown Track"
            let author = (details["author"] as? String ?? "Unknown Artist").replacingOccurrences(of: " - Topic", with: "")
            let lengthSec = Double(details["lengthSeconds"] as? String ?? "0") ?? 0
            return Track(
                id: videoID,
                title: title,
                artist: author,
                album: "",
                durationSeconds: lengthSec,
                artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
            )
        } catch {
            return nil
        }
    }

    // MARK: - Probe Stream Playability (Catches 403 before AVPlayer!)
    private func probeStreamURL(_ url: URL, headers: [String: String], isHLS: Bool) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 7
        if !isHLS {
            req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        }
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if (200..<300).contains(code) && !data.isEmpty {
                return true
            }
            AppLogger.record(.warn, "Probe rejected HTTP \(code) for \(isHLS ? "HLS" : "M4A")")
            return false
        } catch {
            AppLogger.record(.warn, "Probe error: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Multi-Client Verified Ad-Free Stream Resolver
    func resolveAudioStream(videoID: String) async -> ResolvedStream? {
        let candidates = await resolveAudioStreams(videoID: videoID)
        return candidates.first
    }

    func resolveAudioStreams(videoID: String) async -> [ResolvedStream] {
        AppLogger.record(.stream, "Resolving verified stream for videoId=\(videoID)...")
        let visitorData = await ensureVisitorData()

        struct ClientSpec {
            let name: String
            let headerID: String
            let version: String
            let host: String
            let ua: String
            let useAuth: Bool
            let preferHLS: Bool
            let extra: [String: Any]
        }

        let clients: [ClientSpec] = [
            ClientSpec(
                name: "IOS",
                headerID: "5",
                version: "20.10.4",
                host: "https://www.youtube.com",
                ua: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)",
                useAuth: false,
                preferHLS: true,
                extra: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]
            ),
            ClientSpec(
                name: "ANDROID_VR",
                headerID: "28",
                version: "1.61.48",
                host: "https://www.youtube.com",
                ua: "com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
                useAuth: true,
                preferHLS: false,
                extra: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "androidSdkVersion": 32, "osName": "Android", "osVersion": "12L"]
            ),
            ClientSpec(
                name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                headerID: "85",
                version: "2.0",
                host: "https://www.youtube.com",
                ua: "Mozilla/5.0 (PlayStation; PlayStation 5/2.26) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/13.0 Safari/605.1.15",
                useAuth: true,
                preferHLS: false,
                extra: [:]
            ),
            ClientSpec(
                name: "ANDROID_MUSIC",
                headerID: "21",
                version: "7.25.51",
                host: "https://music.youtube.com",
                ua: "com.google.android.apps.youtube.music/7.25.51 (Linux; U; Android 14; Pixel 8 Pro) gzip",
                useAuth: true,
                preferHLS: false,
                extra: ["androidSdkVersion": 34, "osName": "Android", "osVersion": "14"]
            )
        ]

        var verified: [ResolvedStream] = []

        for spec in clients {
            let candidates = await queryPlayerEndpoint(
                videoID: videoID,
                name: spec.name,
                headerID: spec.headerID,
                version: spec.version,
                host: spec.host,
                ua: spec.ua,
                useAuth: spec.useAuth,
                preferHLS: spec.preferHLS,
                visitorData: visitorData,
                extra: spec.extra
            )

            for cand in candidates {
                let ok = await probeStreamURL(cand.url, headers: cand.headers, isHLS: cand.isHLS)
                if ok {
                    AppLogger.record(.stream, "VERIFIED [\(cand.sourceName)] -> \(cand.bitrateLabel)")
                    verified.append(cand)
                    return verified // Return immediately on first verified playable stream!
                }
            }
        }

        // Public Piped API fallback
        if let piped = await resolveViaPipedFallback(videoID: videoID) {
            verified.append(piped)
            return verified
        }

        AppLogger.record(.error, "No playable stream verified for \(videoID)")
        return []
    }

    private func queryPlayerEndpoint(
        videoID: String,
        name: String,
        headerID: String,
        version: String,
        host: String,
        ua: String,
        useAuth: Bool,
        preferHLS: Bool,
        visitorData: String?,
        extra: [String: Any]
    ) async -> [ResolvedStream] {
        guard let url = URL(string: "\(host)/youtubei/v1/player?prettyPrint=false") else {
            return []
        }

        var clientDict: [String: Any] = [
            "clientName": name,
            "clientVersion": version,
            "hl": "en",
            "gl": "IN"
        ]
        if let vd = visitorData {
            clientDict["visitorData"] = vd
        }
        for (k, v) in extra {
            clientDict[k] = v
        }

        var body: [String: Any] = [
            "context": ["client": clientDict],
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        if name == "TVHTML5_SIMPLY_EMBEDDED_PLAYER" {
            body["context"] = [
                "client": clientDict,
                "thirdParty": ["embedUrl": "https://www.youtube.com/"]
            ]
        }

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            req.setValue(headerID, forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
            if let vd = visitorData {
                req.setValue(vd, forHTTPHeaderField: "X-Goog-Visitor-Id")
            }
            if useAuth {
                attachAuthIfAvailable(to: &req, origin: host)
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(code),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                AppLogger.record(.warn, "[\(name)] HTTP \(code)")
                return []
            }

            let playability = root["playabilityStatus"] as? [String: Any]
            let pStatus = playability?["status"] as? String ?? "UNKNOWN"
            let pReason = playability?["reason"] as? String ?? ""

            guard let streamingData = root["streamingData"] as? [String: Any] else {
                AppLogger.record(.warn, "[\(name)] no streamingData | \(pStatus) \(pReason)")
                return []
            }

            var playHeaders: [String: String] = ["User-Agent": ua]
            if useAuth, let cookie = YouTubeAuthManager.shared.cookieHeader {
                playHeaders["Cookie"] = cookie
            }

            var hlsCandidate: ResolvedStream?
            if let hlsStr = streamingData["hlsManifestUrl"] as? String,
               let hlsURL = URL(string: hlsStr) {
                hlsCandidate = ResolvedStream(
                    url: hlsURL,
                    bitrateLabel: "HLS Adaptive",
                    isHLS: true,
                    headers: playHeaders,
                    sourceName: "\(name)-HLS"
                )
            }

            var m4aCandidate: ResolvedStream?
            if let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] {
                let m4aStreams = adaptive.compactMap { fmt -> (url: URL, bitrate: Int)? in
                    guard let mime = fmt["mimeType"] as? String,
                          mime.contains("audio/mp4"),
                          let urlStr = fmt["url"] as? String,
                          let streamURL = URL(string: urlStr) else {
                        return nil
                    }
                    let bitrate = (fmt["averageBitrate"] as? Int) ?? (fmt["bitrate"] as? Int) ?? 128_000
                    return (streamURL, bitrate)
                }.sorted { $0.bitrate > $1.bitrate }

                if let best = m4aStreams.first {
                    let kbps = max(64, best.bitrate / 1000)
                    m4aCandidate = ResolvedStream(
                        url: best.url,
                        bitrateLabel: "AAC \(kbps) kbps",
                        isHLS: false,
                        headers: playHeaders,
                        sourceName: "\(name)-M4A"
                    )
                }
            }

            var muxedCandidate: ResolvedStream?
            if let formats = streamingData["formats"] as? [[String: Any]] {
                for fmt in formats {
                    if let urlStr = fmt["url"] as? String, let streamURL = URL(string: urlStr) {
                        muxedCandidate = ResolvedStream(
                            url: streamURL,
                            bitrateLabel: "MP4 Audio",
                            isHLS: false,
                            headers: playHeaders,
                            sourceName: "\(name)-MP4"
                        )
                        break
                    }
                }
            }

            var out: [ResolvedStream] = []
            if preferHLS {
                if let h = hlsCandidate { out.append(h) }
                if let m = m4aCandidate { out.append(m) }
                if let x = muxedCandidate { out.append(x) }
            } else {
                if let m = m4aCandidate { out.append(m) }
                if let h = hlsCandidate { out.append(h) }
                if let x = muxedCandidate { out.append(x) }
            }
            if out.isEmpty {
                AppLogger.record(.warn, "[\(name)] cipher-only URLs (status=\(pStatus))")
            }
            return out
        } catch {
            AppLogger.record(.warn, "[\(name)] err: \(error.localizedDescription)")
            return []
        }
    }

    private func resolveViaPipedFallback(videoID: String) async -> ResolvedStream? {
        let instances = [
            "https://api.piped.private.coffee",
            "https://pipedapi.kavin.rocks",
            "https://pipedapi.adminforge.de"
        ]
        for host in instances {
            guard let url = URL(string: "\(host)/streams/\(videoID)") else { continue }
            do {
                var req = URLRequest(url: url)
                req.timeoutInterval = 8
                let (data, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                guard code == 200,
                      let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let audioStreams = root["audioStreams"] as? [[String: Any]] else {
                    AppLogger.record(.warn, "[Piped \(host)] HTTP \(code)")
                    continue
                }
                let m4a = audioStreams.compactMap { s -> (URL, Int)? in
                    guard let mime = s["mimeType"] as? String,
                          mime.contains("mp4"),
                          let uStr = s["url"] as? String,
                          let u = URL(string: uStr) else { return nil }
                    let br = (s["bitrate"] as? Int) ?? 128_000
                    return (u, br)
                }.sorted { $0.1 > $1.1 }

                if let best = m4a.first {
                    let kbps = max(64, best.1 / 1000)
                    let ok = await probeStreamURL(best.0, headers: [:], isHLS: false)
                    if ok {
                        AppLogger.record(.stream, "VERIFIED [Piped] -> AAC \(kbps) kbps")
                        return ResolvedStream(url: best.0, bitrateLabel: "AAC \(kbps) kbps", isHLS: false, headers: [:], sourceName: "Piped-M4A")
                    }
                }
                if let hlsStr = root["hls"] as? String, let hlsURL = URL(string: hlsStr) {
                    AppLogger.record(.stream, "VERIFIED [Piped] -> HLS")
                    return ResolvedStream(url: hlsURL, bitrateLabel: "HLS Adaptive", isHLS: true, headers: [:], sourceName: "Piped-HLS")
                }
            } catch {
                AppLogger.record(.warn, "[Piped \(host)] err: \(error.localizedDescription)")
            }
        }
        return nil
    }

    // MARK: - Helpers & Parsers
    func extractYouTubeID(from text: String) -> String? {
        let pattern = "(?:v=|youtu\\.be/|shorts/|embed/)([A-Za-z0-9_-]{11})"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private func parseTracksRecursively(from node: Any) -> [Track] {
        var out: [Track] = []
        if let dict = node as? [String: Any] {
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let track = parseResponsiveListItem(item) {
                out.append(track)
            } else {
                for (_, val) in dict {
                    out.append(contentsOf: parseTracksRecursively(from: val))
                }
            }
        } else if let arr = node as? [Any] {
            for elem in arr {
                out.append(contentsOf: parseTracksRecursively(from: elem))
            }
        }
        return out
    }

    private func parseResponsiveListItem(_ item: [String: Any]) -> Track? {
        var videoID: String?
        if let pid = item["playlistItemData"] as? [String: Any],
           let vid = pid["videoId"] as? String, vid.count == 11 {
            videoID = vid
        }
        if videoID == nil,
           let overlay = item["overlay"] as? [String: Any],
           let btn = overlay["musicItemThumbnailOverlayRenderer"] as? [String: Any],
           let content = btn["content"] as? [String: Any],
           let playBtn = content["musicPlayButtonRenderer"] as? [String: Any],
           let nav = playBtn["playNavigationEndpoint"] as? [String: Any],
           let watch = nav["watchEndpoint"] as? [String: Any],
           let vid = watch["videoId"] as? String, vid.count == 11 {
            videoID = vid
        }
        guard let vid = videoID else { return nil }

        guard let flexCols = item["flexColumns"] as? [[String: Any]], !flexCols.isEmpty else {
            return nil
        }

        let title = extractRunsText(from: flexCols[0])
        guard !title.isEmpty else { return nil }

        var artist = "Unknown Artist"
        var album = ""
        var durationSec: TimeInterval = 0

        if flexCols.count > 1 {
            let runs = extractRunsArray(from: flexCols[1])
            let meaningful = runs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "•" && $0 != "Song" && $0 != "Video" && !$0.lowercased().hasSuffix("plays") && !$0.lowercased().hasSuffix("views") }

            var nonDurationParts: [String] = []
            for part in meaningful {
                if let sec = parseDurationString(part) {
                    durationSec = sec
                } else {
                    nonDurationParts.append(part)
                }
            }

            if let first = nonDurationParts.first {
                artist = first.replacingOccurrences(of: " - Topic", with: "")
            }
            if nonDurationParts.count >= 2 {
                album = nonDurationParts[1]
            }
        }

        var thumbURL = ""
        if let thumb = item["thumbnail"] as? [String: Any],
           let musicThumb = thumb["musicThumbnailRenderer"] as? [String: Any],
           let inner = musicThumb["thumbnail"] as? [String: Any],
           let thumbs = inner["thumbnails"] as? [[String: Any]],
           let best = thumbs.last,
           let urlStr = best["url"] as? String {
            thumbURL = urlStr
        }

        let isExplicit: Bool = {
            guard let badges = item["badges"] as? [[String: Any]] else { return false }
            return "\(badges)".contains("MUSIC_EXPLICIT_BADGE")
        }()

        return Track(
            id: vid,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSec,
            artworkURL: thumbURL,
            isExplicit: isExplicit
        )
    }

    private func parsePlaylistPanelTracks(from node: Any) -> [Track] {
        var out: [Track] = []
        if let dict = node as? [String: Any] {
            if let renderer = dict["playlistPanelVideoRenderer"] as? [String: Any],
               let vid = renderer["videoId"] as? String, vid.count == 11 {
                let title = ((renderer["title"] as? [String: Any])?["runs"] as? [[String: Any]])?
                    .compactMap { $0["text"] as? String }.joined() ?? ""
                let artist = ((renderer["longBylineText"] as? [String: Any])?["runs"] as? [[String: Any]])?
                    .first?["text"] as? String ?? "Unknown Artist"
                let durText = ((renderer["lengthText"] as? [String: Any])?["runs"] as? [[String: Any]])?
                    .compactMap { $0["text"] as? String }.joined() ?? ""
                let thumbs = (renderer["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                let thumbURL = (thumbs?.last?["url"] as? String) ?? ""

                if !title.isEmpty {
                    out.append(Track(
                        id: vid,
                        title: title,
                        artist: artist.replacingOccurrences(of: " - Topic", with: ""),
                        album: "",
                        durationSeconds: parseDurationString(durText) ?? 0,
                        artworkURL: thumbURL
                    ))
                }
            } else {
                for (_, val) in dict {
                    out.append(contentsOf: parsePlaylistPanelTracks(from: val))
                }
            }
        } else if let arr = node as? [Any] {
            for elem in arr {
                out.append(contentsOf: parsePlaylistPanelTracks(from: elem))
            }
        }
        return out
    }

    private func extractRunsArray(from flexCol: [String: Any]) -> [String] {
        guard let renderer = flexCol["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let text = renderer["text"] as? [String: Any],
              let runs = text["runs"] as? [[String: Any]] else {
            return []
        }
        return runs.compactMap { $0["text"] as? String }
    }

    private func extractRunsText(from flexCol: [String: Any]) -> String {
        extractRunsArray(from: flexCol).joined()
    }

    private func parseDurationString(_ s: String) -> TimeInterval? {
        let parts = s.split(separator: ":").compactMap { Int($0) }
        if parts.count == 2 {
            return TimeInterval(parts[0] * 60 + parts[1])
        } else if parts.count == 3 {
            return TimeInterval(parts[0] * 3600 + parts[1] * 60 + parts[2])
        }
        return nil
    }
}
