import Foundation

final class YouTubeMusicService {
    static let shared = YouTubeMusicService()
    private init() {}

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }()

    private var cachedVisitorData: String?
    private var capturedWebKitAudioURLs: [String: URL] = [:]

    func registerCapturedAudioURL(_ url: URL, for videoID: String) {
        capturedWebKitAudioURLs[videoID] = url
    }

    private var tempCacheDir: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sonora_stream_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func tempCacheFilename(trackID: String, bitrateKbps: Int, authGen: Int) -> String {
        "\(trackID)__q\(max(0, bitrateKbps))__g\(authGen).m4a"
    }

    private func parseTempCacheMeta(filename: String, trackID: String) -> (kbps: Int, authGen: Int)? {
        let prefix = "\(trackID)__q"
        guard filename.hasPrefix(prefix), filename.hasSuffix(".m4a") else { return nil }
        let body = String(filename.dropFirst(prefix.count).dropLast(4))
        let parts = body.components(separatedBy: "__g")
        guard parts.count == 2, let kbps = Int(parts[0]), let gen = Int(parts[1]) else { return nil }
        return (kbps, gen)
    }

    /// Purges all temporary streamed M4A files (called on JioSaavn login/logout/entitlement change
    /// so a low-bitrate pre-login cached file can never satisfy a Premium 320 kbps playback request).
    func invalidateTempStreamCache(reason: String) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: tempCacheDir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return }
        var removed = 0
        for file in files {
            if (try? FileManager.default.removeItem(at: file)) != nil {
                removed += 1
            }
        }
        if removed > 0 {
            AppLogger.record(.stream, "Purged \(removed) temp cached M4A file(s) (\(reason))")
        }
    }

    func cachedTempM4AIfExists(trackID: String, preferMaxQuality: Bool = false) -> URL? {
        let currentAuthGen = JioSaavnAuthManager.shared.authGeneration
        let saavnSignedIn = JioSaavnAuthManager.shared.hasSessionCookie

        if let files = try? FileManager.default.contentsOfDirectory(
            at: tempCacheDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        ) {
            var best: (url: URL, kbps: Int)?
            for file in files {
                guard let meta = parseTempCacheMeta(filename: file.lastPathComponent, trackID: trackID) else { continue }
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                      let size = attrs[.size] as? Int64, size > 50_000 else { continue }
                // Reject entries from a prior auth generation when requesting Max Quality
                if preferMaxQuality && meta.authGen != currentAuthGen { continue }
                // Reject low-bitrate cached files (< 250 kbps) when Max Quality + JioSaavn session is active
                if preferMaxQuality && saavnSignedIn && meta.kbps > 0 && meta.kbps < 250 { continue }
                if best == nil || meta.kbps > best!.kbps {
                    best = (file, meta.kbps)
                }
            }
            if let hit = best {
                return hit.url
            }
        }

        // Legacy untagged `<trackID>.m4a`: only reuse when NOT requesting Max Quality under an active JioSaavn session
        if preferMaxQuality && saavnSignedIn {
            return nil
        }
        let legacy = tempCacheDir.appendingPathComponent("\(trackID).m4a")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: legacy.path),
           let size = attrs[.size] as? Int64, size > 50_000 {
            return legacy
        }
        return nil
    }

    /// Background-queue streaming delegate for HTTP 200 / first Range chunk downloads.
    /// Receives native OS network Data buffers off the main thread (eliminating byte-by-byte asyncBytes loops).
    private final class StreamingChunkDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let handle: FileHandle
        private let onProgress: (@Sendable (Int64, Int64) -> Void)?
        private var continuation: CheckedContinuation<(statusCode: Int, bytesWritten: Int64, totalLength: Int64?), Never>?
        private var statusCode: Int = -1
        private var bytesWritten: Int64 = 0
        private var totalLength: Int64?
        private var finished = false
        private let lock = NSLock()

        init(handle: FileHandle, onProgress: (@Sendable (Int64, Int64) -> Void)?) {
            self.handle = handle
            self.onProgress = onProgress
        }

        func run(request: URLRequest) async -> (statusCode: Int, bytesWritten: Int64, totalLength: Int64?) {
            let serialQueue = OperationQueue()
            serialQueue.name = "com.sonora.download.stream"
            serialQueue.qualityOfService = .utility
            serialQueue.maxConcurrentOperationCount = 1
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.timeoutIntervalForResource = 120
            let delegateSession = URLSession(configuration: cfg, delegate: self, delegateQueue: serialQueue)
            let task = delegateSession.dataTask(with: request)

            return await withTaskCancellationHandler {
                await withCheckedContinuation { cont in
                    lock.lock()
                    self.continuation = cont
                    lock.unlock()
                    task.resume()
                }
            } onCancel: {
                task.cancel()
                delegateSession.invalidateAndCancel()
            }
        }

        private func finish(session: URLSession, statusCode: Int, bytes: Int64, total: Int64?) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let cont = continuation
            continuation = nil
            lock.unlock()
            session.finishTasksAndInvalidate()
            cont?.resume(returning: (statusCode, bytes, total))
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                finish(session: session, statusCode: -1, bytes: 0, total: nil)
                return
            }
            statusCode = http.statusCode
            guard (200..<300).contains(http.statusCode) else {
                completionHandler(.cancel)
                finish(session: session, statusCode: http.statusCode, bytes: 0, total: nil)
                return
            }
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/"),
               let total = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) {
                totalLength = total
            } else if http.statusCode == 200, http.expectedContentLength > 0 {
                totalLength = http.expectedContentLength
            }
            if let total = totalLength {
                onProgress?(0, total)
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !data.isEmpty else { return }
            handle.write(data)
            bytesWritten += Int64(data.count)
            onProgress?(bytesWritten, totalLength ?? 0)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if error != nil {
                finish(session: session, statusCode: -1, bytes: bytesWritten, total: totalLength)
            } else {
                onProgress?(bytesWritten, totalLength ?? bytesWritten)
                finish(session: session, statusCode: statusCode, bytes: bytesWritten, total: totalLength)
            }
        }
    }

    // Chunked Range downloader (512 KB chunks) bypasses YouTube googlevideo un-ranged HTTP 403
    private func downloadRangeChunked(stream: ResolvedStream, dest: URL, onProgress: (@Sendable (Int64, Int64) -> Void)? = nil) async -> (ok: Bool, size: Int64, statusCode: Int) {
        let chunkSize: Int64 = 524_288 // 512 KB chunks
        let tmpDest = dest.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: tmpDest)
        FileManager.default.createFile(atPath: tmpDest.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: tmpDest) else {
            return (false, 0, -1)
        }
        defer { try? handle.closeFile() }

        var offset: Int64 = 0
        var totalLength: Int64? = nil

        while true {
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: tmpDest)
                return (false, 0, -999)
            }
            let end = totalLength.map { min(offset + chunkSize - 1, $0 - 1) } ?? (offset + chunkSize - 1)
            var req = URLRequest(url: stream.url)
            req.httpMethod = "GET"
            req.timeoutInterval = 20
            for (k, v) in stream.headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")

            do {
                if onProgress != nil && offset == 0 {
                    // Stream native OS Data chunks on a background queue so HTTP 200 servers report smooth progress
                    // without byte-by-byte asyncBytes overhead or main-thread work.
                    let delegate = StreamingChunkDelegate(handle: handle, onProgress: onProgress)
                    let streamRes = await delegate.run(request: req)
                    if Task.isCancelled {
                        try? FileManager.default.removeItem(at: tmpDest)
                        return (false, 0, -999)
                    }
                    guard (200..<300).contains(streamRes.statusCode) else {
                        try? FileManager.default.removeItem(at: tmpDest)
                        return (false, 0, streamRes.statusCode)
                    }
                    offset += streamRes.bytesWritten
                    if let t = streamRes.totalLength {
                        totalLength = t
                    }
                    if streamRes.statusCode == 200 {
                        break
                    }
                    if let total = totalLength, offset >= total {
                        break
                    }
                    if offset < chunkSize && totalLength == nil {
                        break
                    }
                    continue
                }

                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    try? FileManager.default.removeItem(at: tmpDest)
                    return (false, 0, -1)
                }
                guard (200..<300).contains(http.statusCode), !data.isEmpty else {
                    try? FileManager.default.removeItem(at: tmpDest)
                    return (false, 0, http.statusCode)
                }

                handle.write(data)
                offset += Int64(data.count)

                if totalLength == nil {
                    if let cr = http.value(forHTTPHeaderField: "Content-Range"),
                       let slash = cr.lastIndex(of: "/"),
                       let total = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) {
                        totalLength = total
                    } else if http.statusCode == 200 {
                        onProgress?(offset, offset)
                        break
                    }
                }
                onProgress?(offset, totalLength ?? 0)

                if let total = totalLength, offset >= total {
                    break
                }
                if data.count < Int(chunkSize) && totalLength == nil {
                    break
                }
            } catch {
                try? FileManager.default.removeItem(at: tmpDest)
                return (false, 0, -1)
            }
        }

        try? handle.closeFile()
        guard offset > 32_000 else {
            try? FileManager.default.removeItem(at: tmpDest)
            return (false, 0, 200)
        }
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: tmpDest, to: dest)
            return (true, offset, 206)
        } catch {
            try? FileManager.default.removeItem(at: tmpDest)
            return (false, 0, -1)
        }
    }

    // Download verified M4A stream via chunked Range requests to local quality/auth-tagged .m4a file
    func downloadToTempM4A(stream: ResolvedStream, trackID: String) async -> URL? {
        let authGen = JioSaavnAuthManager.shared.authGeneration
        let targetKbps = stream.bitrateKbps ?? 0
        if let existing = cachedTempM4AIfExists(trackID: trackID, preferMaxQuality: targetKbps >= 250) {
            let size = (try? FileManager.default.attributesOfItem(atPath: existing.path)[.size] as? Int64) ?? 0
            AppLogger.record(.stream, "Using cached local M4A (\(String(format: "%.1f", Double(size)/1_048_576.0)) MB)")
            return existing
        }

        let dest = tempCacheDir.appendingPathComponent(
            tempCacheFilename(trackID: trackID, bitrateKbps: targetKbps, authGen: authGen)
        )
        let start = Date()
        let res = await downloadRangeChunked(stream: stream, dest: dest)
        if res.ok {
            let elapsed = Date().timeIntervalSince(start)
            AppLogger.record(.stream, "Cached \(String(format: "%.2f", Double(res.size)/1_048_576.0)) MB in \(String(format: "%.2f", elapsed))s [\(stream.sourceName)]")
            pruneTempCacheIfNeeded()
            return dest
        } else {
            AppLogger.record(.warn, "M4A chunked download [\(stream.sourceName)] HTTP \(res.statusCode)")
            return nil
        }
    }

    func downloadToDestination(
        stream: ResolvedStream,
        dest: URL,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async -> Bool {
        let res = await downloadRangeChunked(stream: stream, dest: dest, onProgress: onProgress)
        return res.ok
    }

    func downloadToDestinationWithSize(
        stream: ResolvedStream,
        dest: URL,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async -> (ok: Bool, size: Int64) {
        let res = await downloadRangeChunked(stream: stream, dest: dest, onProgress: onProgress)
        return (res.ok, res.size)
    }

    /// Pre-caches the upcoming track using the exact same JioSaavn-first quality selection as live playback
    /// so crossfade/Next/Radio Mix never inherit a lower-bitrate YouTube file when 320 kbps JioSaavn is available.
    func precacheTrack(track: Track, preferMaxQuality: Bool) async {
        if cachedTempM4AIfExists(trackID: track.id, preferMaxQuality: preferMaxQuality) != nil { return }
        if preferMaxQuality,
           let saavn = await JioSaavnService.shared.resolve320Stream(
               title: track.title,
               artist: track.artist,
               expectedDuration: track.durationSeconds
           ),
           !saavn.isHLS {
            _ = await downloadToTempM4A(stream: saavn, trackID: track.id)
            return
        }
        guard let resolved = await resolveAudioStream(videoID: track.id, preferMaxQuality: preferMaxQuality),
              !resolved.isHLS else { return }
        _ = await downloadToTempM4A(stream: resolved, trackID: track.id)
    }

    func precacheTrack(videoID: String, preferMaxQuality: Bool) async {
        if cachedTempM4AIfExists(trackID: videoID, preferMaxQuality: preferMaxQuality) != nil { return }
        guard let resolved = await resolveAudioStream(videoID: videoID, preferMaxQuality: preferMaxQuality),
              !resolved.isHLS else { return }
        _ = await downloadToTempM4A(stream: resolved, trackID: videoID)
    }

    private func pruneTempCacheIfNeeded() {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: tempCacheDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ), files.count > 24 else { return }

        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        for old in sorted.prefix(files.count - 18) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    private let nonAudioSongKeywords: [String] = [
        "full video", "official video", "music video", "video song", "lyrical video",
        "4k video", "hd video", "8k video", "official teaser", "teaser", "trailer",
        "behind the scenes", "making of", "status video", "whatsapp status",
        "jukebox", "non stop", "non-stop", "nonstop", "party mix", "dj mix",
        "megamix", "mashup video", "all trending", "top 50", "top 100",
        "playlist", "shorts", "podcast", "full episode", "audio jukebox",
        "1 hour", "2 hour", "3 hour", "hour loop", "continuous mix"
    ]

    func isLikelyAICover(_ track: Track) -> Bool {
        AISlopDetector.shared.evaluate(track: track).shouldSkip
    }

    func isPureAudioSong(_ track: Track, allowVideosAsAudio: Bool = false) -> Bool {
        let titleLower = track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artistLower = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let combined = "\(titleLower) \(artistLower)"

        // Always reject broken / deleted / grey placeholder artwork cards
        let art = track.artworkURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if art.isEmpty || art.contains("no_thumbnail") || art.contains("default_playlist") || art.contains("c0x00ffffff") {
            return false
        }

        // Reject ultra-long compilations/1-hour streams (>15 min) and ultra-short teasers (<40s)
        if track.durationSeconds > 900 || (track.durationSeconds > 0 && track.durationSeconds < 40) {
            return false
        }

        // When YouTube Videos as Audio is ON, allow regular music videos as audio (still block spam jukeboxes/playlists)
        if allowVideosAsAudio {
            let spamOnly = ["jukebox", "non stop", "non-stop", "nonstop", "party mix", "1 hour", "2 hour", "3 hour", "all trending", "playlist", "podcast", "full episode", "trailer", "teaser", "behind the scenes"]
            return !spamOnly.contains(where: { combined.contains($0) })
        }

        // Strict audio-only mode: reject all video songs, compilations, jukeboxes, playlists
        if track.durationSeconds > 600 { return false }
        if nonAudioSongKeywords.contains(where: { combined.contains($0) }) {
            return false
        }
        if titleLower.contains("trending") && (titleLower.contains("songs") || titleLower.contains("hits")) {
            return false
        }
        return true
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

    private func webRemixRequest(endpoint: String, body: [String: Any]) throws -> URLRequest {
        let url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("1.20260101.01.00", forHTTPHeaderField: "X-YouTube-Client-Version")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        attachAuthIfAvailable(to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    private var webRemixContext: [String: Any] {
        [
            "client": [
                "clientName": "WEB_REMIX",
                "clientVersion": "1.20260101.01.00",
                "hl": "en",
                "gl": "IN"
            ]
        ]
    }

    private static let uaVisionOS = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private static let uaIOSProducer = "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private static let uaChromeDesktop = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    private static let uaAndroidVR165 = "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
    private static let uaAndroidVR143 = "com.google.android.apps.youtube.vr.oculus/1.43.32 (Linux; U; Android 10; Quest Build/QP1A.190711.020) gzip"
    private static let uaAndroidMusic = "com.google.android.apps.youtube.music/7.29.52 (Linux; U; Android 14) gzip"

    private func ensureVisitorData() async -> String? {
        if let cached = cachedVisitorData, !cached.isEmpty { return cached }
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false") else { return nil }
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "VISIONOS",
                    "clientVersion": "1.02",
                    "hl": "en",
                    "gl": "IN"
                ]
            ]
        ]
        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue(Self.uaVisionOS, forHTTPHeaderField: "User-Agent")
            req.setValue("101", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("1.02", forHTTPHeaderField: "X-YouTube-Client-Version")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await session.data(for: req)
            if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let respCtx = root["responseContext"] as? [String: Any],
               let vd = respCtx["visitorData"] as? String, !vd.isEmpty {
                cachedVisitorData = vd
                AppLogger.record(.net, "Fetched VISIONOS visitorData (\(vd.prefix(12))...)")
                return vd
            }
        } catch {
            AppLogger.record(.warn, "visitor_id fetch failed: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - Live Autocomplete Search Suggestions
    func fetchSearchSuggestions(query: String) async -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2,
              let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q=\(encoded)") else {
            return []
        }
        do {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 4
            req.setValue(Self.uaChromeDesktop, forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let arr = try JSONSerialization.jsonObject(with: data) as? [Any],
                  arr.count > 1,
                  let list = arr[1] as? [String] else {
                return []
            }
            return Array(list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(8))
        } catch {
            return []
        }
    }

    // MARK: - Search (YouTube Music WEB_REMIX InnerTube)
    func search(query: String, filter: SearchFilter = .songs, filterAI: Bool = true, allowVideosAsAudio: Bool = true) async -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let directID = extractYouTubeID(from: trimmed) {
            AppLogger.record(.net, "Direct YouTube URL detected: \(directID)")
            if let track = await fetchTrackMetadata(videoID: directID) {
                return [track]
            }
        }

        var body: [String: Any] = [
            "context": webRemixContext,
            "query": trimmed
        ]
        switch filter {
        case .songs:
            body["params"] = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
        case .all:
            break
        }

        do {
            let req = try webRemixRequest(endpoint: "search", body: body)
            let (data, _) = try await session.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data)
            let strictSongsOnly = !allowVideosAsAudio && filter == .songs
            var rawTracks = parseTracksRecursively(from: json, songsOnly: strictSongsOnly)

            func dedupAndFilter(_ input: [Track]) -> [Track] {
                var seen = Set<String>()
                return input.filter { t in
                    guard !seen.contains(t.id) else { return false }
                    seen.insert(t.id)
                    guard isPureAudioSong(t, allowVideosAsAudio: allowVideosAsAudio) else { return false }
                    return !filterAI || !isLikelyAICover(t)
                }
            }

            var tracks = dedupAndFilter(rawTracks)

            // Targeted retrieval fallback ONLY when a multi-token query did not yield an exact
            // studio Title + Artist match in the first page (zero extra latency on already-exact hits):
            // 1) Fetch Top Results (.all) when in .songs mode to capture YT Music's Top Result card
            //    (musicCardShelfRenderer), and/or
            // 2) Fetch page 2 via nextContinuationData if available.
            let queryTokenCount = SearchRelevanceRanker.tokenize(SearchRelevanceRanker.normalize(trimmed)).count
            if queryTokenCount >= 2 && !SearchRelevanceRanker.hasExactStudioTitleArtistMatch(in: tracks, for: trimmed) {
                let ctoken = extractFirstContinuationToken(from: json)
                async let topCardTracks: [Track] = (filter == .songs)
                    ? fetchSearchAuxiliary(query: trimmed, ctoken: nil, songsOnly: strictSongsOnly)
                    : []
                async let pageTwoTracks: [Track] = (ctoken != nil)
                    ? fetchSearchAuxiliary(query: trimmed, ctoken: ctoken, songsOnly: strictSongsOnly)
                    : []
                let extra = await topCardTracks + pageTwoTracks
                if !extra.isEmpty {
                    rawTracks.append(contentsOf: extra)
                    tracks = dedupAndFilter(rawTracks)
                }
            }

            let ranked = SearchRelevanceRanker.rank(tracks: tracks, for: trimmed)
            AppLogger.record(.net, "Search '\(trimmed)' -> \(ranked.count) tracks (ranked)")
            return ranked
        } catch {
            AppLogger.record(.error, "Search failed: \(error.localizedDescription)")
            return []
        }
    }

    private func fetchSearchAuxiliary(query: String, ctoken: String?, songsOnly: Bool) async -> [Track] {
        do {
            var body: [String: Any] = ["context": webRemixContext]
            let endpoint: String
            if let ctoken, !ctoken.isEmpty {
                let encoded = ctoken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ctoken
                endpoint = "search?ctoken=\(encoded)&continuation=\(encoded)&type=next"
            } else {
                body["query"] = query
                endpoint = "search"
            }
            var req: URLRequest
            if endpoint.contains("?") {
                guard let url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)&prettyPrint=false") else { return [] }
                req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
                req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
                req.setValue("1", forHTTPHeaderField: "X-Youtube-Client-Name")
                req.setValue("1.20250101.01.00", forHTTPHeaderField: "X-Youtube-Client-Version")
                req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
                attachAuthIfAvailable(to: &req)
                req.httpBody = try JSONSerialization.data(withJSONObject: body)
            } else {
                req = try webRemixRequest(endpoint: endpoint, body: body)
            }
            let (data, resp) = try await session.data(for: req)
            guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? -1) else { return [] }
            let json = try JSONSerialization.jsonObject(with: data)
            return parseTracksRecursively(from: json, songsOnly: songsOnly)
        } catch {
            return []
        }
    }

    private func extractFirstContinuationToken(from node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let next = dict["nextContinuationData"] as? [String: Any],
               let tok = next["continuation"] as? String, !tok.isEmpty {
                return tok
            }
            for key in dict.keys.sorted() {
                if let val = dict[key], let found = extractFirstContinuationToken(from: val) {
                    return found
                }
            }
        } else if let arr = node as? [Any] {
            for elem in arr {
                if let found = extractFirstContinuationToken(from: elem) {
                    return found
                }
            }
        }
        return nil
    }

    // MARK: - Two-Way YT Music Like & Dislike Sync
    enum TrackRating: String {
        case like = "LIKE"
        case dislike = "DISLIKE"
        case indifferent = "INDIFFERENT"
    }

    func rateTrack(videoID: String, liked: Bool) async -> Bool {
        await rateTrack(videoID: videoID, rating: liked ? .like : .indifferent)
    }

    func rateTrack(videoID: String, rating: TrackRating) async -> Bool {
        guard YouTubeAuthManager.shared.cookieHeader != nil else { return false }
        let endpoint: String
        switch rating {
        case .like: endpoint = "like/like"
        case .dislike: endpoint = "like/dislike"
        case .indifferent: endpoint = "like/removelike"
        }
        let body: [String: Any] = [
            "context": webRemixContext,
            "target": ["videoId": videoID]
        ]
        do {
            let req = try webRemixRequest(endpoint: endpoint, body: body)
            let (_, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if (200..<300).contains(code) {
                AppLogger.record(.auth, "YT Music rated \(videoID) -> \(rating.rawValue)")
                return true
            }
            AppLogger.record(.warn, "YT Music rate (\(rating.rawValue)) HTTP \(code)")
        } catch {
            AppLogger.record(.warn, "YT Music rate error: \(error.localizedDescription)")
        }
        return false
    }

    /// Fetch live YouTube Music likeStatus ("LIKE" / "DISLIKE" / "INDIFFERENT") for the current track
    func fetchTrackRating(videoID: String) async -> TrackRating? {
        guard YouTubeAuthManager.shared.cookieHeader != nil else { return nil }
        let body: [String: Any] = [
            "context": webRemixContext,
            "videoId": videoID,
            "isAudioOnly": true
        ]
        do {
            let req = try webRemixRequest(endpoint: "next", body: body)
            let (data, resp) = try await session.data(for: req)
            guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? -1),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            if let statusStr = findFirstStringValue(forKey: "likeStatus", in: json),
               let parsed = TrackRating(rawValue: statusStr.uppercased()) {
                return parsed
            }
        } catch {}
        return nil
    }

    /// Native YouTube Music Lyrics Fallback (exact videoID -> MPLYt_ browseId -> lyrics text)
    func fetchYTMusicLyrics(videoID: String) async -> String? {
        let nextBody: [String: Any] = [
            "context": webRemixContext,
            "videoId": videoID,
            "isAudioOnly": true
        ]
        do {
            let nextReq = try webRemixRequest(endpoint: "next", body: nextBody)
            let (nextData, nextResp) = try await session.data(for: nextReq)
            guard (200..<300).contains((nextResp as? HTTPURLResponse)?.statusCode ?? -1),
                  let nextJson = try JSONSerialization.jsonObject(with: nextData) as? [String: Any],
                  let lyricsBrowseID = findLyricsBrowseID(in: nextJson) else {
                return nil
            }

            let browseBody: [String: Any] = [
                "context": webRemixContext,
                "browseId": lyricsBrowseID
            ]
            let browseReq = try webRemixRequest(endpoint: "browse", body: browseBody)
            let (bData, bResp) = try await session.data(for: browseReq)
            guard (200..<300).contains((bResp as? HTTPURLResponse)?.statusCode ?? -1),
                  let bJson = try JSONSerialization.jsonObject(with: bData) as? [String: Any] else {
                return nil
            }
            return findLyricsText(in: bJson)
        } catch {
            return nil
        }
    }

    private func findFirstStringValue(forKey targetKey: String, in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let s = dict[targetKey] as? String, !s.isEmpty { return s }
            for (_, v) in dict {
                if let found = findFirstStringValue(forKey: targetKey, in: v) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findFirstStringValue(forKey: targetKey, in: item) { return found }
            }
        }
        return nil
    }

    private func findLyricsBrowseID(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let bid = dict["browseId"] as? String, bid.hasPrefix("MPLYt") {
                return bid
            }
            for (_, v) in dict {
                if let found = findLyricsBrowseID(in: v) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findLyricsBrowseID(in: item) { return found }
            }
        }
        return nil
    }

    private func findLyricsText(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let shelf = dict["musicDescriptionShelfRenderer"] as? [String: Any],
               let desc = shelf["description"] as? [String: Any],
               let runs = desc["runs"] as? [[String: Any]] {
                let text = runs.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                if text.count > 20 { return text }
            }
            for (_, v) in dict {
                if let found = findLyricsText(in: v) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findLyricsText(in: item) { return found }
            }
        }
        return nil
    }

    // MARK: - Signed-In YT Music Sync (Home, Liked Songs, Playlists, Albums)
    func fetchLikedMusic() async -> [Track] {
        guard YouTubeAuthManager.shared.cookieHeader != nil else { return [] }
        let tracks = await fetchCollectionTracks(browseID: "VLLM")
        AppLogger.record(.auth, "Fetched \(tracks.count) YT Music Liked Songs")
        return tracks
    }

    func fetchUserPlaylists() async -> [YTCollectionItem] {
        guard YouTubeAuthManager.shared.cookieHeader != nil else { return [] }
        let items = await fetchBrowseCollections(browseID: "FEmusic_liked_playlists", defaultIsAlbum: false)
        AppLogger.record(.auth, "Synced \(items.count) YT Music playlists")
        return items
    }

    func fetchUserAlbums() async -> [YTCollectionItem] {
        guard YouTubeAuthManager.shared.cookieHeader != nil else { return [] }
        let items = await fetchBrowseCollections(browseID: "FEmusic_liked_albums", defaultIsAlbum: true)
        AppLogger.record(.auth, "Synced \(items.count) YT Music albums")
        return items
    }

    private func fetchBrowseCollections(browseID: String, defaultIsAlbum: Bool) async -> [YTCollectionItem] {
        let body: [String: Any] = [
            "context": webRemixContext,
            "browseId": browseID
        ]
        do {
            let req = try webRemixRequest(endpoint: "browse", body: body)
            let (data, _) = try await session.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data)
            var out = parseCollectionsRecursively(from: json, defaultIsAlbum: defaultIsAlbum)
            var seen = Set<String>()
            out = out.filter { item in
                guard !item.id.isEmpty, !seen.contains(item.id) else { return false }
                seen.insert(item.id)
                return true
            }
            return out
        } catch {
            return []
        }
    }

    func fetchCollectionTracks(browseID: String) async -> [Track] {
        let normalizedID: String
        if browseID.hasPrefix("PL") || browseID.hasPrefix("RD") || browseID.hasPrefix("OLAK") {
            normalizedID = "VL\(browseID)"
        } else {
            normalizedID = browseID
        }
        let body: [String: Any] = [
            "context": webRemixContext,
            "browseId": normalizedID
        ]
        do {
            let req = try webRemixRequest(endpoint: "browse", body: body)
            let (data, _) = try await session.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data)
            var tracks = parseTracksRecursively(from: json)
            var seen = Set<String>()
            tracks = tracks.filter { t in
                guard !seen.contains(t.id) else { return false }
                seen.insert(t.id)
                return true
            }
            return tracks
        } catch {
            return []
        }
    }

    func fetchPersonalizedHome(filterAI: Bool = true, allowVideosAsAudio: Bool = true) async -> [HomeSection] {
        var sections: [HomeSection] = []
        if YouTubeAuthManager.shared.cookieHeader != nil {
            let body: [String: Any] = [
                "context": webRemixContext,
                "browseId": "FEmusic_home"
            ]
            if let req = try? webRemixRequest(endpoint: "browse", body: body),
               let (data, _) = try? await session.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) {
                let parsed = parseHomeShelves(from: json, filterAI: filterAI)
                sections.append(contentsOf: parsed)
                if !parsed.isEmpty {
                    AppLogger.record(.auth, "Synced \(parsed.count) personalized YT Music Home shelves")
                }
            }
        }

        if sections.count < 3 {
            let curated = await fetchHomeSections(filterAI: filterAI, allowVideosAsAudio: allowVideosAsAudio)
            let existingTitles = Set(sections.map { $0.title.lowercased() })
            for sec in curated where !existingTitles.contains(sec.title.lowercased()) {
                sections.append(sec)
            }
        }
        return sections
    }

    // MARK: - Dedicated Artist & Album Pages
    func fetchArtistPage(name: String, browseID: String? = nil, filterAI: Bool = true) async -> ArtistPageData {
        var topTracks: [Track] = []
        var albums: [YTCollectionItem] = []
        var heroArtURL: URL?

        if let bid = browseID, !bid.isEmpty {
            let body: [String: Any] = [
                "context": webRemixContext,
                "browseId": bid
            ]
            if let req = try? webRemixRequest(endpoint: "browse", body: body),
               let (data, _) = try? await session.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) {
                topTracks = parseTracksRecursively(from: json).filter { !filterAI || !isLikelyAICover($0) }
                albums = parseCollectionsRecursively(from: json, defaultIsAlbum: true)
                    .filter { $0.id.hasPrefix("MPREb_") || $0.isAlbum }
                if let headerURL = extractHeaderThumbnail(from: json) {
                    heroArtURL = URL(string: headerURL)
                }
            }
        }

        if topTracks.isEmpty {
            topTracks = await search(query: "\(name) top songs", filter: .songs, filterAI: filterAI)
        }
        if albums.isEmpty {
            albums = await searchAlbums(query: name)
        }

        var seen = Set<String>()
        topTracks = topTracks.filter { t in
            guard !seen.contains(t.id) else { return false }
            seen.insert(t.id)
            return true
        }
        var seenAlb = Set<String>()
        albums = albums.filter { a in
            guard !seenAlb.contains(a.id) else { return false }
            seenAlb.insert(a.id)
            return true
        }

        if heroArtURL == nil {
            heroArtURL = topTracks.first?.highResArtworkURL
        }

        return ArtistPageData(
            name: name,
            subtitle: "\(topTracks.count) tracks • \(albums.count) albums",
            artworkURL: heroArtURL,
            topTracks: Array(topTracks.prefix(25)),
            albums: Array(albums.prefix(12))
        )
    }

    func searchAlbums(query: String) async -> [YTCollectionItem] {
        let body: [String: Any] = [
            "context": webRemixContext,
            "query": query,
            "params": "EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D" // Albums filter
        ]
        do {
            let req = try webRemixRequest(endpoint: "search", body: body)
            let (data, _) = try await session.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data)
            return parseCollectionsRecursively(from: json, defaultIsAlbum: true)
        } catch {
            return []
        }
    }

    // MARK: - Curated Home Discovery Sections
    func fetchHomeSections(filterAI: Bool = true, allowVideosAsAudio: Bool = true) async -> [HomeSection] {
        let queries: [(title: String, subtitle: String, query: String)] = [
            ("Top Picks for You", "Trending Audio", "Arijit Singh Pritam Shashwat Sachdev Bollywood songs"),
            ("Punjabi Essentials", "Fresh Beats", "Karan Aujla Diljit Dosanjh AP Dhillon Shubh songs"),
            ("Global Pop", "Top Audio Hits", "The Weeknd Billie Eilish Sabrina Carpenter Dua Lipa songs"),
            ("Late Night Chill", "Acoustic & Lo-Fi", "Anuv Jain Mitraz Prateek Kuhad Hindi acoustic songs")
        ]

        return await withTaskGroup(of: (Int, HomeSection?).self) { group in
            for (idx, q) in queries.enumerated() {
                group.addTask {
                    let results = await self.search(query: q.query, filter: .songs, filterAI: filterAI, allowVideosAsAudio: allowVideosAsAudio)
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

    // MARK: - Autoplay / Radio Mix Queue (RDAMVM<videoId> with RD<videoId> fallback)
    func fetchRadioQueue(seedVideoID: String, filterAI: Bool = true, allowVideosAsAudio: Bool = true) async -> [Track] {
        let playlistIDs = ["RDAMVM\(seedVideoID)", "RD\(seedVideoID)"]
        for pid in playlistIDs {
            let body: [String: Any] = [
                "context": webRemixContext,
                "videoId": seedVideoID,
                "playlistId": pid,
                "isAudioOnly": true,
                "enablePersistentPlaylistPanel": true,
                "tunerSettingValue": "AUTOMIX_SETTING_NORMAL"
            ]
            do {
                let req = try webRemixRequest(endpoint: "next", body: body)
                let (data, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                guard (200..<300).contains(code) else {
                    AppLogger.record(.warn, "Radio queue [\(pid)] HTTP \(code)")
                    continue
                }
                let json = try JSONSerialization.jsonObject(with: data)
                var tracks = parsePlaylistPanelTracks(from: json)
                var seen = Set<String>([seedVideoID])
                tracks = tracks.filter { t in
                    guard !seen.contains(t.id) else { return false }
                    seen.insert(t.id)
                    guard isPureAudioSong(t, allowVideosAsAudio: allowVideosAsAudio) else { return false }
                    if filterAI {
                        let assessment = AISlopDetector.shared.evaluate(track: t)
                        if assessment.shouldSkip {
                            AppLogger.record(.info, "AI filter skipped radio candidate '\(t.title)' by \(t.artist) — \(assessment.summaryLine)")
                            return false
                        }
                    }
                    return true
                }
                if !tracks.isEmpty {
                    AppLogger.record(.net, "Radio queue [\(pid)] -> \(tracks.count) tracks")
                    return tracks
                }
            } catch {
                AppLogger.record(.warn, "Radio queue [\(pid)] error: \(error.localizedDescription)")
            }
        }
        AppLogger.record(.warn, "Radio queue for \(seedVideoID) returned 0 tracks")
        return []
    }

    // MARK: - Non-Blocking Async AI-Slop Metadata Enrichment (Cached per VideoID & Artist)
    func enrichTrackForAIFilter(track: Track) async -> TrackAIEnrichment? {
        if let cached = AISlopDetector.shared.cachedEnrichment(for: track.id) {
            return cached
        }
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
            "videoId": track.id
        ]
        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 7
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("20.10.4", forHTTPHeaderField: "X-YouTube-Client-Version")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let vd = root["videoDetails"] as? [String: Any] else { return nil }

            let author = vd["author"] as? String
            let desc = vd["shortDescription"] as? String
            let keywords = (vd["keywords"] as? [String]) ?? []
            let viewCount = (vd["viewCount"] as? String).flatMap { Int($0) } ?? (vd["viewCount"] as? Int)
            let isTopicAuthor = (author ?? "").localizedCaseInsensitiveContains(" - Topic")
                || (desc ?? "").localizedCaseInsensitiveContains("Auto-generated by YouTube")

            var releaseYear: Int?
            var labelOrDistributor: String?
            if let desc {
                for line in desc.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("Provided to YouTube by ") {
                        labelOrDistributor = String(trimmed.dropFirst("Provided to YouTube by ".count))
                    } else if trimmed.hasPrefix("℗ ") || trimmed.hasPrefix("Released on: ") {
                        if labelOrDistributor == nil && trimmed.hasPrefix("℗ ") {
                            labelOrDistributor = String(trimmed.dropFirst(2))
                        }
                        if releaseYear == nil, let y = Self.extractFourDigitYear(from: trimmed) {
                            releaseYear = y
                        }
                    }
                }
            }

            let microformat = (root["microformat"] as? [String: Any])?["playerMicroformatRenderer"] as? [String: Any]
            if releaseYear == nil, let pubDate = microformat?["publishDate"] as? String {
                releaseYear = Self.extractFourDigitYear(from: pubDate)
            }
            let mfStr = microformat.map { "\($0)".lowercased() } ?? ""
            let isSynthetic = mfStr.contains("synthetic")
                || mfStr.contains("altered")
                || keywords.contains { $0.lowercased() == "ai generated" || $0.lowercased() == "synthetic content" }

            let enrichment = TrackAIEnrichment(
                videoID: track.id,
                author: author,
                description: desc,
                keywords: keywords,
                viewCount: viewCount,
                releaseYear: releaseYear,
                labelOrDistributor: labelOrDistributor,
                isAlteredOrSyntheticContent: isSynthetic,
                isTopicAuthor: isTopicAuthor
            )
            AISlopDetector.shared.storeEnrichment(enrichment)

            // If micro-audience recent Topic upload and artist profile isn't cached yet, fetch lightweight artist release count
            if isTopicAuthor, (viewCount ?? Int.max) < 15_000, (releaseYear ?? 0) >= 2025,
               AISlopDetector.shared.cachedArtistProfile(for: track.artist) == nil {
                await enrichArtistProfileIfNeeded(artist: track.artist)
            }
            return enrichment
        } catch {
            return nil
        }
    }

    private func enrichArtistProfileIfNeeded(artist: String) async {
        let normArtist = AISlopDetector.normalizeText(artist)
        guard !normArtist.isEmpty, AISlopDetector.shared.cachedArtistProfile(for: artist) == nil else { return }
        let results = await search(query: artist, filter: .songs, filterAI: false, allowVideosAsAudio: true)
        let matching = results.filter { AISlopDetector.normalizeText($0.artist) == normArtist }
        let latestYear = matching.compactMap { AISlopDetector.shared.cachedContext(for: $0).releaseYear }.max()
            ?? Calendar.current.component(.year, from: Date())
        AISlopDetector.shared.storeArtistProfile(ArtistReleaseProfile(
            normalizedArtist: normArtist,
            recentTrackCount: matching.count,
            latestReleaseYear: latestYear
        ))
    }

    private static func extractFourDigitYear(from text: String) -> Int? {
        guard let rx = try? NSRegularExpression(pattern: #"\b(20[1-3]\d)\b"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = rx.firstMatch(in: text, range: range),
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[r])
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

    // MARK: - Vektor-Grade 2-Stage Byte & HLS Segment Probe
    private func probeStreamURL(_ url: URL, headers: [String: String], isHLS: Bool) async -> Bool {
        if isHLS {
            return await probeHlsManifestAndSegment(url, headers: headers)
        }
        return await probeDirectByteUrl(url, headers: headers)
    }

    private func probeDirectByteUrl(_ url: URL, headers: [String: String]) async -> Bool {
        // Probe 1: First 1 KB with Accept-Encoding: identity
        var req1 = URLRequest(url: url)
        req1.httpMethod = "GET"
        req1.timeoutInterval = 7
        req1.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req1.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        for (k, v) in headers { req1.setValue(v, forHTTPHeaderField: k) }

        do {
            let (d1, r1) = try await session.data(for: req1)
            let c1 = (r1 as? HTTPURLResponse)?.statusCode ?? -1
            guard (c1 == 200 || c1 == 206), !d1.isEmpty else {
                AppLogger.record(.warn, "Probe1 rejected HTTP \(c1)")
                return false
            }

            // Probe 2: 128 KB offset (catches YouTube PoToken/SABR 403 mid-stream blocks)
            var req2 = URLRequest(url: url)
            req2.httpMethod = "GET"
            req2.timeoutInterval = 7
            req2.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            req2.setValue("bytes=131072-132095", forHTTPHeaderField: "Range")
            for (k, v) in headers { req2.setValue(v, forHTTPHeaderField: k) }

            let (_, r2) = try await session.data(for: req2)
            let c2 = (r2 as? HTTPURLResponse)?.statusCode ?? -1
            let ok2 = (c2 == 200 || c2 == 206 || c2 == 416)
            if !ok2 {
                AppLogger.record(.warn, "Probe2 (128KB) rejected HTTP \(c2)")
            }
            return ok2
        } catch {
            AppLogger.record(.warn, "Direct probe error: \(error.localizedDescription)")
            return false
        }
    }

    private func probeHlsManifestAndSegment(_ masterURL: URL, headers: [String: String]) async -> Bool {
        var reqM = URLRequest(url: masterURL)
        reqM.httpMethod = "GET"
        reqM.timeoutInterval = 7
        for (k, v) in headers { reqM.setValue(v, forHTTPHeaderField: k) }

        do {
            let (dM, rM) = try await session.data(for: reqM)
            guard (rM as? HTTPURLResponse)?.statusCode == 200,
                  let m3u8 = String(data: dM, encoding: .utf8),
                  m3u8.contains("#EXTM3U") else {
                return false
            }

            guard let firstChildStr = m3u8.components(separatedBy: .newlines)
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { $0.hasPrefix("http://") || $0.hasPrefix("https://") }),
                  let firstChildURL = URL(string: firstChildStr) else {
                return false
            }

            let segmentURL: URL
            if firstChildStr.contains(".m3u8") || firstChildStr.contains("manifest.googlevideo.com") {
                var reqC = URLRequest(url: firstChildURL)
                reqC.httpMethod = "GET"
                reqC.timeoutInterval = 7
                for (k, v) in headers { reqC.setValue(v, forHTTPHeaderField: k) }
                let (dC, rC) = try await session.data(for: reqC)
                guard (rC as? HTTPURLResponse)?.statusCode == 200,
                      let sub = String(data: dC, encoding: .utf8),
                      let segStr = sub.components(separatedBy: .newlines)
                        .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                        .first(where: { $0.hasPrefix("http://") || $0.hasPrefix("https://") }),
                      let sURL = URL(string: segStr) else {
                    return false
                }
                segmentURL = sURL
            } else {
                segmentURL = firstChildURL
            }

            var reqS = URLRequest(url: segmentURL)
            reqS.httpMethod = "GET"
            reqS.timeoutInterval = 7
            reqS.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            reqS.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            for (k, v) in headers { reqS.setValue(v, forHTTPHeaderField: k) }
            let (_, rS) = try await session.data(for: reqS)
            let cS = (rS as? HTTPURLResponse)?.statusCode ?? -1
            return cS == 200 || cS == 206
        } catch {
            AppLogger.record(.warn, "HLS probe error: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Vektor Multi-Client Verified Ad-Free Stream Resolver
    func resolveAudioStream(videoID: String, preferMaxQuality: Bool = true) async -> ResolvedStream? {
        let candidates = await resolveAudioStreams(videoID: videoID, preferMaxQuality: preferMaxQuality)
        return candidates.first
    }

    func resolveVideoStream(videoID: String) async -> ResolvedStream? {
        AppLogger.record(.stream, "Resolving Video stream for \(videoID)...")
        let visitorData = await ensureVisitorData()
        let cands = await queryPlayerEndpoint(
            videoID: videoID,
            name: "VISIONOS",
            headerID: "101",
            version: "1.02",
            host: "https://www.youtube.com",
            ua: Self.uaVisionOS,
            useAuth: false,
            preferHLS: true,
            wantVideo: true,
            visitorData: visitorData,
            extra: ["deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471"]
        )
        for cand in cands {
            if await probeStreamURL(cand.url, headers: cand.headers, isHLS: cand.isHLS) {
                AppLogger.record(.stream, "VERIFIED VIDEO [\(cand.sourceName)] -> \(cand.bitrateLabel)")
                return cand
            }
        }
        return nil
    }

    func resolveAudioStreams(videoID: String, preferMaxQuality: Bool = true) async -> [ResolvedStream] {
        AppLogger.record(.stream, "Resolving Vektor-grade stream for videoId=\(videoID)...")
        let visitorData = await ensureVisitorData()
        let hasAuth = YouTubeAuthManager.shared.cookieHeader != nil

        struct ClientSpec {
            let name: String
            let headerID: String
            let version: String
            let host: String
            let ua: String
            let useAuth: Bool
            let preferHLS: Bool
            let extra: [String: Any]
            let embedUrl: String?
        }

        var clients: [ClientSpec] = []

        // 1. Signed-in YT Music Max Quality (itag 141 — 256 kbps AAC)
        if preferMaxQuality && hasAuth {
            clients.append(ClientSpec(
                name: "IOS_MUSIC",
                headerID: "26",
                version: "7.29",
                host: "https://music.youtube.com",
                ua: "com.google.ios.youtubemusic/7.29 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)",
                useAuth: true,
                preferHLS: false,
                extra: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"],
                embedUrl: nil
            ))
        }

        // 2. Vektor's exact proven working clients (VISIONOS -> IOS_PRODUCER -> WEB_EMBEDDED_PLAYER -> ANDROID_VR -> ANDROID_MUSIC)
        clients.append(contentsOf: [
            ClientSpec(
                name: "VISIONOS",
                headerID: "101",
                version: "1.02",
                host: "https://www.youtube.com",
                ua: Self.uaVisionOS,
                useAuth: false,
                preferHLS: false,
                extra: ["deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471"],
                embedUrl: nil
            ),
            ClientSpec(
                name: "IOS_PRODUCER",
                headerID: "92",
                version: "0.147.945",
                host: "https://www.youtube.com",
                ua: Self.uaIOSProducer,
                useAuth: false,
                preferHLS: false,
                extra: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"],
                embedUrl: nil
            ),
            ClientSpec(
                name: "WEB_EMBEDDED_PLAYER",
                headerID: "56",
                version: "1.20260708.01.00",
                host: "https://www.youtube.com",
                ua: Self.uaChromeDesktop,
                useAuth: false,
                preferHLS: false,
                extra: [:],
                embedUrl: "https://www.youtube.com/"
            ),
            ClientSpec(
                name: "ANDROID_VR",
                headerID: "28",
                version: "1.65.10",
                host: "https://www.youtube.com",
                ua: Self.uaAndroidVR165,
                useAuth: false,
                preferHLS: false,
                extra: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": 32],
                embedUrl: nil
            ),
            ClientSpec(
                name: "ANDROID_VR",
                headerID: "28",
                version: "1.43.32",
                host: "https://www.youtube.com",
                ua: Self.uaAndroidVR143,
                useAuth: false,
                preferHLS: false,
                extra: ["deviceMake": "Oculus", "deviceModel": "Quest", "osName": "Android", "osVersion": "10", "androidSdkVersion": 29],
                embedUrl: nil
            ),
            ClientSpec(
                name: "ANDROID_MUSIC",
                headerID: "21",
                version: "7.29.52",
                host: "https://music.youtube.com",
                ua: Self.uaAndroidMusic,
                useAuth: hasAuth,
                preferHLS: false,
                extra: ["osName": "Android", "osVersion": "14", "androidSdkVersion": 34],
                embedUrl: nil
            )
        ])

        // If user is signed in, also allow authenticated VISIONOS retry after anonymous attempts
        if hasAuth {
            clients.append(ClientSpec(
                name: "VISIONOS",
                headerID: "101",
                version: "1.02",
                host: "https://www.youtube.com",
                ua: Self.uaVisionOS,
                useAuth: true,
                preferHLS: false,
                extra: ["deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471"],
                embedUrl: nil
            ))
        }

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
                wantVideo: false,
                visitorData: visitorData,
                extra: spec.extra,
                embedUrl: spec.embedUrl
            )

            for cand in candidates {
                let ok = await probeStreamURL(cand.url, headers: cand.headers, isHLS: cand.isHLS)
                if ok {
                    AppLogger.record(.stream, "VERIFIED OK [\(cand.sourceName)] -> \(cand.bitrateLabel)")
                    verified.append(cand)
                    // Return immediately on first verified stream for instant <0.4s playback!
                    return verified
                }
            }
        }

        if verified.isEmpty, let piped = await resolveViaPipedFallback(videoID: videoID) {
            verified.append(piped)
        }
        if verified.isEmpty, let inv = await resolveViaInvidiousFallback(videoID: videoID) {
            verified.append(inv)
        }

        if verified.isEmpty {
            AppLogger.record(.error, "No playable stream verified for \(videoID)")
        }
        return verified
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
        wantVideo: Bool,
        visitorData: String?,
        extra: [String: Any],
        embedUrl: String? = nil
    ) async -> [ResolvedStream] {
        guard let url = URL(string: "\(host)/youtubei/v1/player?prettyPrint=false") else {
            return []
        }

        var clientDict: [String: Any] = [
            "clientName": name,
            "clientVersion": version,
            "userAgent": ua,
            "hl": "en",
            "gl": "IN"
        ]
        if let vd = visitorData, !vd.isEmpty {
            clientDict["visitorData"] = vd
        }
        for (k, v) in extra {
            clientDict[k] = v
        }

        var contextDict: [String: Any] = ["client": clientDict]
        if let emb = embedUrl {
            contextDict["thirdParty"] = ["embedUrl": emb]
        }

        let body: [String: Any] = [
            "context": contextDict,
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            req.setValue(headerID, forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
            if let vd = visitorData, !vd.isEmpty {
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
                    bitrateLabel: wantVideo ? "Video HD" : "HLS HQ",
                    isHLS: true,
                    headers: playHeaders,
                    sourceName: "\(name)-HLS"
                )
            }

            var muxedCandidate: ResolvedStream?
            if let formats = streamingData["formats"] as? [[String: Any]] {
                let sortedMuxed = formats.compactMap { fmt -> (url: URL, height: Int)? in
                    guard let urlStr = fmt["url"] as? String, let streamURL = URL(string: urlStr) else { return nil }
                    let h = (fmt["height"] as? Int) ?? 360
                    return (streamURL, h)
                }.sorted { $0.height > $1.height }

                if let best = sortedMuxed.first {
                    muxedCandidate = ResolvedStream(
                        url: best.url,
                        bitrateLabel: wantVideo ? "Video \(best.height)p" : "MP4 HQ",
                        isHLS: false,
                        headers: playHeaders,
                        sourceName: "\(name)-MP4"
                    )
                }
            }

            if wantVideo {
                var out: [ResolvedStream] = []
                if let h = hlsCandidate { out.append(h) }
                if let x = muxedCandidate { out.append(x) }
                return out
            }

            var m4aCandidate: ResolvedStream?
            if let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] {
                let m4aStreams = adaptive.compactMap { fmt -> (url: URL, bitrate: Int?, itag: Int, codec: String)? in
                    guard let mime = fmt["mimeType"] as? String,
                          mime.contains("audio/mp4"),
                          let urlStr = fmt["url"] as? String,
                          let streamURL = URL(string: urlStr) else {
                        return nil
                    }
                    let itag = (fmt["itag"] as? Int) ?? 0
                    let rawBitrate = (fmt["averageBitrate"] as? Int) ?? (fmt["bitrate"] as? Int)
                    let bitrate = (rawBitrate ?? 0) > 0 ? rawBitrate : nil
                    let codec = mime.lowercased().contains("opus") ? "Opus" : "AAC"
                    return (streamURL, bitrate, itag, codec)
                }.sorted { a, b in
                    if a.itag == 141 && b.itag != 141 { return true }
                    if b.itag == 141 && a.itag != 141 { return false }
                    return (a.bitrate ?? 0) > (b.bitrate ?? 0)
                }

                if let best = m4aStreams.first {
                    let kbps = best.bitrate.map { Int((Double($0) / 1000.0).rounded()) }
                    let label = kbps.map { "\($0) kbps \(best.codec)" } ?? best.codec
                    m4aCandidate = ResolvedStream(
                        url: best.url,
                        bitrateLabel: label,
                        isHLS: false,
                        headers: playHeaders,
                        sourceName: "\(name)-M4A",
                        bitrateKbps: kbps,
                        codec: best.codec
                    )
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
                    continue
                }
                let m4a = audioStreams.compactMap { s -> (URL, Int?)? in
                    guard let mime = s["mimeType"] as? String,
                          mime.contains("mp4"),
                          let uStr = s["url"] as? String,
                          let u = URL(string: uStr) else { return nil }
                    let rawBr = s["bitrate"] as? Int
                    let br = (rawBr ?? 0) > 0 ? rawBr : nil
                    return (u, br)
                }.sorted { ($0.1 ?? 0) > ($1.1 ?? 0) }

                if let best = m4a.first {
                    let kbps = best.1.map { Int((Double($0) / 1000.0).rounded()) }
                    let label = kbps.map { "\($0) kbps AAC" } ?? "AAC"
                    let ok = await probeStreamURL(best.0, headers: [:], isHLS: false)
                    if ok {
                        AppLogger.record(.stream, "VERIFIED [Piped] -> \(label)")
                        return ResolvedStream(url: best.0, bitrateLabel: label, isHLS: false, headers: [:], sourceName: "Piped-M4A", bitrateKbps: kbps, codec: "AAC")
                    }
                }
                if let hlsStr = root["hls"] as? String, let hlsURL = URL(string: hlsStr) {
                    return ResolvedStream(url: hlsURL, bitrateLabel: "HLS Adaptive", isHLS: true, headers: [:], sourceName: "Piped-HLS")
                }
            } catch {}
        }
        return nil
    }


    private func resolveViaInvidiousFallback(videoID: String) async -> ResolvedStream? {
        let instances = [
            "https://inv.nadeko.net",
            "https://invidious.nerdvpn.de",
            "https://yewtu.be"
        ]
        for host in instances {
            guard let url = URL(string: "\(host)/api/v1/videos/\(videoID)?fields=adaptiveFormats") else { continue }
            do {
                var req = URLRequest(url: url)
                req.timeoutInterval = 7
                let (data, resp) = try await session.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200,
                      let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let formats = root["adaptiveFormats"] as? [[String: Any]] else { continue }
                let m4a = formats.compactMap { f -> (URL, Int?)? in
                    guard let type = f["type"] as? String, type.contains("audio/mp4"),
                          let uStr = f["url"] as? String, let u = URL(string: uStr) else { return nil }
                    let rawBr = (f["bitrate"] as? String).flatMap { Int($0) } ?? (f["bitrate"] as? Int)
                    let br = (rawBr ?? 0) > 0 ? rawBr : nil
                    return (u, br)
                }.sorted { ($0.1 ?? 0) > ($1.1 ?? 0) }
                if let best = m4a.first {
                    let ok = await probeStreamURL(best.0, headers: [:], isHLS: false)
                    if ok {
                        let kbps = best.1.map { Int((Double($0) / 1000.0).rounded()) }
                        let label = kbps.map { "\($0) kbps AAC" } ?? "AAC"
                        AppLogger.record(.stream, "VERIFIED [Invidious] -> \(label)")
                        return ResolvedStream(url: best.0, bitrateLabel: label, isHLS: false, headers: [:], sourceName: "Invidious-M4A", bitrateKbps: kbps, codec: "AAC")
                    }
                }
            } catch {}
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

    private func parseHomeShelves(from node: Any, filterAI: Bool) -> [HomeSection] {
        var shelves: [HomeSection] = []
        collectShelves(node: node, filterAI: filterAI, out: &shelves)
        return Array(shelves.prefix(6))
    }

    private func collectShelves(node: Any, filterAI: Bool, out: inout [HomeSection]) {
        if let dict = node as? [String: Any] {
            if let shelf = dict["musicCarouselShelfRenderer"] as? [String: Any] {
                let header = shelf["header"] as? [String: Any]
                let basic = header?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
                let title = extractTextFromRuns(basic?["title"])
                let subtitle = extractTextFromRuns(basic?["strapline"])
                if !title.isEmpty, let contents = shelf["contents"] {
                    var tracks = parseTracksRecursively(from: contents, songsOnly: true)
                    var seen = Set<String>()
                    tracks = tracks.filter { t in
                        guard !seen.contains(t.id) else { return false }
                        seen.insert(t.id)
                        guard isPureAudioSong(t) else { return false }
                        return !filterAI || !isLikelyAICover(t)
                    }
                    if tracks.count >= 2 {
                        out.append(HomeSection(
                            title: title,
                            subtitle: subtitle.isEmpty ? "YouTube Music" : subtitle,
                            tracks: Array(tracks.prefix(15))
                        ))
                    }
                }
            } else {
                for (_, val) in dict {
                    collectShelves(node: val, filterAI: filterAI, out: &out)
                }
            }
        } else if let arr = node as? [Any] {
            for elem in arr {
                collectShelves(node: elem, filterAI: filterAI, out: &out)
            }
        }
    }

    private func parseCollectionsRecursively(from node: Any, defaultIsAlbum: Bool) -> [YTCollectionItem] {
        var out: [YTCollectionItem] = []
        if let dict = node as? [String: Any] {
            if let twoRow = dict["musicTwoRowItemRenderer"] as? [String: Any],
               let item = parseTwoRowCollection(twoRow, defaultIsAlbum: defaultIsAlbum) {
                out.append(item)
            } else if let listItem = dict["musicResponsiveListItemRenderer"] as? [String: Any],
                      let item = parseListCollection(listItem, defaultIsAlbum: defaultIsAlbum) {
                out.append(item)
            } else {
                for (_, val) in dict {
                    out.append(contentsOf: parseCollectionsRecursively(from: val, defaultIsAlbum: defaultIsAlbum))
                }
            }
        } else if let arr = node as? [Any] {
            for elem in arr {
                out.append(contentsOf: parseCollectionsRecursively(from: elem, defaultIsAlbum: defaultIsAlbum))
            }
        }
        return out
    }

    private func parseTwoRowCollection(_ item: [String: Any], defaultIsAlbum: Bool) -> YTCollectionItem? {
        let nav = item["navigationEndpoint"] as? [String: Any]
        let browse = nav?["browseEndpoint"] as? [String: Any]
        guard let browseID = browse?["browseId"] as? String, !browseID.isEmpty else { return nil }
        guard browseID.hasPrefix("MPREb_") || browseID.hasPrefix("VL") || browseID.hasPrefix("PL") || browseID.hasPrefix("OLAK") else {
            return nil
        }
        let title = extractTextFromRuns(item["title"])
        guard !title.isEmpty else { return nil }
        let subtitle = extractTextFromRuns(item["subtitle"])
        let thumbURL = extractThumbnailURL(from: item["thumbnailRenderer"])
        let isAlbum = browseID.hasPrefix("MPREb_") || defaultIsAlbum
        return YTCollectionItem(id: browseID, title: title, subtitle: subtitle, artworkURL: thumbURL, isAlbum: isAlbum)
    }

    private func parseListCollection(_ item: [String: Any], defaultIsAlbum: Bool) -> YTCollectionItem? {
        let nav = item["navigationEndpoint"] as? [String: Any]
        let browse = nav?["browseEndpoint"] as? [String: Any]
        guard let browseID = browse?["browseId"] as? String,
              browseID.hasPrefix("MPREb_") || browseID.hasPrefix("VL") else { return nil }
        guard let flexCols = item["flexColumns"] as? [[String: Any]], !flexCols.isEmpty else { return nil }
        let title = extractRunsText(from: flexCols[0])
        guard !title.isEmpty else { return nil }
        let subtitle = flexCols.count > 1 ? extractRunsText(from: flexCols[1]) : ""
        let thumbURL = extractThumbnailURL(from: item["thumbnail"])
        return YTCollectionItem(id: browseID, title: title, subtitle: subtitle, artworkURL: thumbURL, isAlbum: browseID.hasPrefix("MPREb_") || defaultIsAlbum)
    }

    private func extractHeaderThumbnail(from node: Any) -> String? {
        guard let dict = node as? [String: Any] else { return nil }
        if let header = dict["header"] as? [String: Any] {
            for (_, val) in header {
                if let sub = val as? [String: Any] {
                    let url = extractThumbnailURL(from: sub["thumbnail"])
                    if !url.isEmpty { return url }
                }
            }
        }
        return nil
    }

    private func extractThumbnailURL(from node: Any?) -> String {
        guard let dict = node as? [String: Any] else { return "" }
        if let musicThumb = dict["musicThumbnailRenderer"] as? [String: Any],
           let inner = musicThumb["thumbnail"] as? [String: Any],
           let thumbs = inner["thumbnails"] as? [[String: Any]],
           let best = thumbs.last,
           let urlStr = best["url"] as? String {
            return urlStr
        }
        if let thumbs = dict["thumbnails"] as? [[String: Any]],
           let best = thumbs.last,
           let urlStr = best["url"] as? String {
            return urlStr
        }
        return ""
    }

    private func extractTextFromRuns(_ node: Any?) -> String {
        guard let dict = node as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]] else { return "" }
        return runs.compactMap { $0["text"] as? String }.joined()
    }

    private static let deterministicJSONKeyPriority: [String] = [
        "contents", "tabs", "tabRenderer", "content", "sectionListRenderer",
        "musicCardShelfRenderer", "musicShelfRenderer", "musicCarouselShelfRenderer",
        "items"
    ]

    private func parseTracksRecursively(from node: Any, songsOnly: Bool = false) -> [Track] {
        var out: [Track] = []
        if let dict = node as? [String: Any] {
            if let card = dict["musicCardShelfRenderer"] as? [String: Any] {
                if let topTrack = parseCardShelfTopTrack(card, songsOnly: songsOnly) {
                    out.append(topTrack)
                }
                if let contents = card["contents"] {
                    out.append(contentsOf: parseTracksRecursively(from: contents, songsOnly: songsOnly))
                }
                return out
            }
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let track = parseResponsiveListItem(item, songsOnly: songsOnly) {
                out.append(track)
            } else if let twoRow = dict["musicTwoRowItemRenderer"] as? [String: Any],
                      let track = parseTwoRowTrack(twoRow, songsOnly: songsOnly) {
                out.append(track)
            } else {
                var visited = Set<String>()
                for key in Self.deterministicJSONKeyPriority {
                    if let val = dict[key] {
                        visited.insert(key)
                        out.append(contentsOf: parseTracksRecursively(from: val, songsOnly: songsOnly))
                    }
                }
                for key in dict.keys.sorted() where !visited.contains(key) {
                    if let val = dict[key] {
                        out.append(contentsOf: parseTracksRecursively(from: val, songsOnly: songsOnly))
                    }
                }
            }
        } else if let arr = node as? [Any] {
            for elem in arr {
                out.append(contentsOf: parseTracksRecursively(from: elem, songsOnly: songsOnly))
            }
        }
        return out
    }

    /// Parses YouTube Music's "Top result" card (`musicCardShelfRenderer`) when it represents a song/video.
    private func parseCardShelfTopTrack(_ card: [String: Any], songsOnly: Bool) -> Track? {
        var watchEndpoint: [String: Any]?
        if let onTap = card["onTap"] as? [String: Any],
           let watch = onTap["watchEndpoint"] as? [String: Any] {
            watchEndpoint = watch
        } else if let titleDict = card["title"] as? [String: Any],
                  let runs = titleDict["runs"] as? [[String: Any]] {
            for run in runs {
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let watch = nav["watchEndpoint"] as? [String: Any] {
                    watchEndpoint = watch
                    break
                }
            }
        }
        guard let watch = watchEndpoint,
              let vid = watch["videoId"] as? String, vid.count == 11 else {
            return nil
        }
        if songsOnly, let mvType = extractMusicVideoType(from: watch),
           mvType != "MUSIC_VIDEO_TYPE_ATV" {
            return nil
        }
        let title = extractTextFromRuns(card["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        var artist = "Unknown Artist"
        var album = ""
        var durationSec: TimeInterval = 0
        var artistBrowseID: String?
        var albumBrowseID: String?
        var isTopicChannel = false

        if let subDict = card["subtitle"] as? [String: Any],
           let runs = subDict["runs"] as? [[String: Any]] {
            var parts: [String] = []
            for run in runs {
                let rawText = (run["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerText = rawText.lowercased()
                if songsOnly && (rawText == "Video" || lowerText.hasSuffix("views") || lowerText == "episode" || lowerText == "podcast") {
                    return nil
                }
                if rawText.isEmpty || rawText == "•" || rawText == "Song" || rawText == "Video"
                    || lowerText.hasSuffix("plays") || lowerText.hasSuffix("views") {
                    continue
                }
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let browse = nav["browseEndpoint"] as? [String: Any],
                   let bid = browse["browseId"] as? String {
                    if bid.hasPrefix("UC") && artistBrowseID == nil {
                        artistBrowseID = bid
                    } else if bid.hasPrefix("MPREb_") && albumBrowseID == nil {
                        albumBrowseID = bid
                    }
                }
                if let sec = parseDurationString(rawText) {
                    durationSec = sec
                } else {
                    parts.append(rawText)
                }
            }
            if let first = parts.first {
                isTopicChannel = first.localizedCaseInsensitiveContains(" - Topic")
                artist = first.replacingOccurrences(of: " - Topic", with: "")
            }
            if parts.count >= 2 {
                album = parts[1]
            }
        }

        let thumbURL = extractThumbnailURL(from: card["thumbnail"])
        let track = Track(
            id: vid,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSec,
            artworkURL: thumbURL,
            artistBrowseID: artistBrowseID,
            albumBrowseID: albumBrowseID
        )
        AISlopDetector.shared.registerContext(TrackAISignalsContext(
            track: track,
            isTopicChannel: isTopicChannel
        ))
        return track
    }

    private func extractMusicVideoType(from watchEndpoint: [String: Any]?) -> String? {
        guard let configs = watchEndpoint?["watchEndpointMusicSupportedConfigs"] as? [String: Any],
              let musicConfig = configs["watchEndpointMusicConfig"] as? [String: Any],
              let mvType = musicConfig["musicVideoType"] as? String else { return nil }
        return mvType
    }

    private func parseTwoRowTrack(_ item: [String: Any], songsOnly: Bool = false) -> Track? {
        let nav = item["navigationEndpoint"] as? [String: Any]
        let watch = nav?["watchEndpoint"] as? [String: Any]
        guard let vid = watch?["videoId"] as? String, vid.count == 11 else { return nil }
        if songsOnly, let mvType = extractMusicVideoType(from: watch),
           mvType != "MUSIC_VIDEO_TYPE_ATV" {
            return nil
        }
        let title = extractTextFromRuns(item["title"])
        guard !title.isEmpty else { return nil }
        let subtitle = extractTextFromRuns(item["subtitle"])
        let subLower = subtitle.lowercased()
        if songsOnly && (subLower.contains("views") || subLower.contains("video") || subLower.contains("playlist") || subLower.contains("episode")) {
            return nil
        }
        let artist = subtitle.components(separatedBy: "•").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown Artist"
        let thumbURL = extractThumbnailURL(from: item["thumbnailRenderer"])
        return Track(id: vid, title: title, artist: artist.isEmpty ? "Unknown Artist" : artist, artworkURL: thumbURL)
    }

    private func parseResponsiveListItem(_ item: [String: Any], songsOnly: Bool = false) -> Track? {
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
            if songsOnly, let mvType = extractMusicVideoType(from: watch),
               mvType != "MUSIC_VIDEO_TYPE_ATV" {
                return nil
            }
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
        var artistBrowseID: String?
        var albumBrowseID: String?
        var isTopicChannel = false

        if flexCols.count > 1 {
            let runObjects = extractRunObjects(from: flexCols[1])
            var nonDurationParts: [String] = []
            for run in runObjects {
                let rawText = (run["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerText = rawText.lowercased()
                if songsOnly && (rawText == "Video" || lowerText.hasSuffix("views") || lowerText == "episode" || lowerText == "podcast") {
                    return nil
                }
                if rawText.isEmpty || rawText == "•" || rawText == "Song" || rawText == "Video"
                    || lowerText.hasSuffix("plays") || lowerText.hasSuffix("views") {
                    continue
                }
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let browse = nav["browseEndpoint"] as? [String: Any],
                   let bid = browse["browseId"] as? String {
                    if bid.hasPrefix("UC") && artistBrowseID == nil {
                        artistBrowseID = bid
                    } else if bid.hasPrefix("MPREb_") && albumBrowseID == nil {
                        albumBrowseID = bid
                    }
                }
                if let sec = parseDurationString(rawText) {
                    durationSec = sec
                } else {
                    nonDurationParts.append(rawText)
                }
            }

            if let first = nonDurationParts.first {
                isTopicChannel = first.localizedCaseInsensitiveContains(" - Topic")
                artist = first.replacingOccurrences(of: " - Topic", with: "")
            }
            if nonDurationParts.count >= 2 {
                album = nonDurationParts[1]
            }
        }

        let thumbURL = extractThumbnailURL(from: item["thumbnail"])

        let isExplicit: Bool = {
            guard let badges = item["badges"] as? [[String: Any]] else { return false }
            return "\(badges)".contains("MUSIC_EXPLICIT_BADGE")
        }()

        let track = Track(
            id: vid,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSec,
            artworkURL: thumbURL,
            isExplicit: isExplicit,
            artistBrowseID: artistBrowseID,
            albumBrowseID: albumBrowseID
        )
        AISlopDetector.shared.registerContext(TrackAISignalsContext(
            track: track,
            isTopicChannel: isTopicChannel
        ))
        return track
    }

    private func parsePlaylistPanelTracks(from node: Any) -> [Track] {
        var out: [Track] = []
        if let dict = node as? [String: Any] {
            if let wrapper = dict["playlistPanelVideoWrapperRenderer"] as? [String: Any] {
                if let primary = wrapper["primaryRenderer"] {
                    out.append(contentsOf: parsePlaylistPanelTracks(from: primary))
                } else if let counterpart = wrapper["counterpart"] {
                    out.append(contentsOf: parsePlaylistPanelTracks(from: counterpart))
                }
                return out
            }
            if let renderer = dict["playlistPanelVideoRenderer"] as? [String: Any],
               let vid = renderer["videoId"] as? String, vid.count == 11 {
                let title = ((renderer["title"] as? [String: Any])?["runs"] as? [[String: Any]])?
                    .compactMap { $0["text"] as? String }.joined() ?? ""
                let bylineRuns = ((renderer["longBylineText"] as? [String: Any])?["runs"] as? [[String: Any]]) ?? []
                let rawArtist = (bylineRuns.first?["text"] as? String) ?? "Unknown Artist"
                let isTopicChannel = rawArtist.localizedCaseInsensitiveContains(" - Topic")
                let cleanArtist = rawArtist.replacingOccurrences(of: " - Topic", with: "")

                var artistBrowseID: String?
                var albumName = ""
                var albumBrowseID: String?
                var releaseYear: Int?
                for run in bylineRuns {
                    let txt = (run["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let browse = ((run["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
                    if let browse {
                        if browse.hasPrefix("UC") && artistBrowseID == nil {
                            artistBrowseID = browse
                        } else if browse.hasPrefix("MPREb_") && albumBrowseID == nil {
                            albumBrowseID = browse
                            if albumName.isEmpty { albumName = txt }
                        }
                    } else if releaseYear == nil, txt.count == 4, let y = Int(txt), (1950...2035).contains(y) {
                        releaseYear = y
                    }
                }

                let durText = ((renderer["lengthText"] as? [String: Any])?["runs"] as? [[String: Any]])?
                    .compactMap { $0["text"] as? String }.joined() ?? ""
                let thumbs = (renderer["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                let thumbURL = (thumbs?.last?["url"] as? String) ?? ""

                if !title.isEmpty {
                    let track = Track(
                        id: vid,
                        title: title,
                        artist: cleanArtist,
                        album: albumName,
                        durationSeconds: parseDurationString(durText) ?? 0,
                        artworkURL: thumbURL,
                        artistBrowseID: artistBrowseID,
                        albumBrowseID: albumBrowseID
                    )
                    AISlopDetector.shared.registerContext(TrackAISignalsContext(
                        track: track,
                        isTopicChannel: isTopicChannel,
                        releaseYear: releaseYear,
                        channelName: rawArtist
                    ))
                    out.append(track)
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

    private func extractRunObjects(from flexCol: [String: Any]) -> [[String: Any]] {
        guard let renderer = flexCol["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let text = renderer["text"] as? [String: Any],
              let runs = text["runs"] as? [[String: Any]] else {
            return []
        }
        return runs
    }

    private func extractRunsArray(from flexCol: [String: Any]) -> [String] {
        extractRunObjects(from: flexCol).compactMap { $0["text"] as? String }
    }

    private func extractRunsText(from flexCol: [String: Any]) -> String {
        extractRunsArray(from: flexCol).joined()
    }

    private func parseDurationString(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 2 {
            return TimeInterval(parts[0] * 60 + parts[1])
        } else {
            return TimeInterval(parts[0] * 3600 + parts[1] * 60 + parts[2])
        }
    }
}
