import Foundation

final class YouTubeMusicService {
    static let shared = YouTubeMusicService()
    private init() {}

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private let aiSlopKeywords: [String] = [
        "ai cover", "ai voice", "ai generated", "ai song", "ai version",
        "voice clone", "suno ai", "udio", "rvc cover", "(ai)", "[ai]"
    ]

    func isLikelyAICover(_ track: Track) -> Bool {
        let combined = "\(track.title) \(track.artist)".lowercased()
        return aiSlopKeywords.contains { combined.contains($0) }
    }

    // MARK: - Search (YouTube Music WEB_REMIX InnerTube)
    func search(query: String, filter: SearchFilter = .songs, filterAI: Bool = true) async -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Direct YouTube URL support
        if let directID = extractYouTubeID(from: trimmed) {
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

        // YT Music search filter params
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
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, _) = try await session.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data)
            var tracks = parseTracksRecursively(from: json)

            // Deduplicate by video ID
            var seen = Set<String>()
            tracks = tracks.filter { t in
                guard !seen.contains(t.id) else { return false }
                seen.insert(t.id)
                return !filterAI || !isLikelyAICover(t)
            }
            return tracks
        } catch {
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
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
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
            return tracks
        } catch {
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
                    "clientVersion": "19.45.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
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
            req.setValue("com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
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

    // MARK: - Multi-Client Direct Ad-Free Audio Stream Resolver
    func resolveAudioStream(videoID: String) async -> ResolvedStream? {
        let clients: [(name: String, version: String, ua: String, extra: [String: Any])] = [
            (
                "IOS",
                "19.45.4",
                "com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X)",
                ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.1.0.22B83"]
            ),
            (
                "ANDROID_VR",
                "1.60.19",
                "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
                ["androidSdkVersion": 32, "osName": "Android", "osVersion": "12L"]
            ),
            (
                "ANDROID_MUSIC",
                "7.25.51",
                "com.google.android.apps.youtube.music/7.25.51 (Linux; U; Android 14; Pixel 8 Pro) gzip",
                ["androidSdkVersion": 34, "osName": "Android", "osVersion": "14"]
            ),
            (
                "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                "2.0",
                "Mozilla/5.0 (PlayStation; PlayStation 5/2.26) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/13.0 Safari/605.1.15",
                [:]
            )
        ]

        for client in clients {
            if let resolved = await queryPlayerEndpoint(videoID: videoID, client: client) {
                return resolved
            }
        }
        return nil
    }

    private func queryPlayerEndpoint(
        videoID: String,
        client: (name: String, version: String, ua: String, extra: [String: Any])
    ) async -> ResolvedStream? {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }

        var clientDict: [String: Any] = [
            "clientName": client.name,
            "clientVersion": client.version,
            "hl": "en",
            "gl": "IN"
        ]
        for (k, v) in client.extra {
            clientDict[k] = v
        }

        let body: [String: Any] = [
            "context": ["client": clientDict],
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(client.ua, forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let streamingData = root["streamingData"] as? [String: Any] else {
                return nil
            }

            // 1. Prefer highest-bitrate M4A / AAC audio-only adaptive format (natively decoded by AVPlayer)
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
                    return ResolvedStream(url: best.url, bitrateLabel: "AAC \(kbps) kbps", isHLS: false)
                }
            }

            // 2. Fallback to HLS manifest (works seamlessly in AVPlayer on iOS)
            if let hlsStr = streamingData["hlsManifestUrl"] as? String,
               let hlsURL = URL(string: hlsStr) {
                return ResolvedStream(url: hlsURL, bitrateLabel: "HLS Adaptive", isHLS: true)
            }

            // 3. Fallback to muxed formats (itag 18 MP4)
            if let formats = streamingData["formats"] as? [[String: Any]] {
                for fmt in formats {
                    if let urlStr = fmt["url"] as? String, let streamURL = URL(string: urlStr) {
                        return ResolvedStream(url: streamURL, bitrateLabel: "MP4 Audio", isHLS: false)
                    }
                }
            }
        } catch {
            return nil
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
        // Video ID from overlay or playlistItemData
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

        // Flex columns: [0] = Title, [1] = Artist • Album • Duration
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

        // Thumbnail
        var thumbURL = ""
        if let thumb = item["thumbnail"] as? [String: Any],
           let musicThumb = thumb["musicThumbnailRenderer"] as? [String: Any],
           let inner = musicThumb["thumbnail"] as? [String: Any],
           let thumbs = inner["thumbnails"] as? [[String: Any]],
           let best = thumbs.last,
           let urlStr = best["url"] as? String {
            thumbURL = urlStr
        }

        // Explicit badge check
        let isExplicit: Bool = {
            guard let badges = item["badges"] as? [[String: Any]] else { return false }
            let raw = "\(badges)"
            return raw.contains("MUSIC_EXPLICIT_BADGE")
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
