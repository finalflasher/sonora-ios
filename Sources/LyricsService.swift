import Foundation

final class LyricsService {
    static let shared = LyricsService()
    private init() {}

    struct LrcLibResponse: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    struct LyricsResult {
        let synced: [SyncedLyricLine]
        let plain: String?
        let source: String?
    }

    func fetchLyrics(
        title: String,
        artist: String,
        duration: TimeInterval,
        videoID: String? = nil
    ) async -> LyricsResult {
        let cleanTitle = cleanQuery(title)
        let cleanArtist = primaryArtist(from: cleanQuery(artist))
        var bestPlainFallback: (text: String, source: String)? = nil

        // 1. LRCLIB Exact Match (fastest & highest timing precision when duration matches)
        var comps = URLComponents(string: "https://lrclib.net/api/get")
        comps?.queryItems = [
            URLQueryItem(name: "track_name", value: cleanTitle),
            URLQueryItem(name: "artist_name", value: cleanArtist),
            duration > 15 ? URLQueryItem(name: "duration", value: "\(Int(duration.rounded()))") : nil
        ].compactMap { $0 }

        if let url = comps?.url, let exact = await requestLrcLibSingle(url: url, expectedDuration: duration) {
            if !exact.synced.isEmpty {
                AppLogger.record(.info, "Lyrics [LRCLIB Exact]: \(exact.synced.count) synced lines")
                return LyricsResult(synced: exact.synced, plain: exact.plain, source: "LRCLIB • Synced")
            }
            if let p = exact.plain, !p.isEmpty {
                bestPlainFallback = (p, "LRCLIB")
            }
        }

        // 2. LRCLIB Scored Search (strict duration & title/artist scoring so remixes/wrong versions NEVER desync vocals)
        var searchComps = URLComponents(string: "https://lrclib.net/api/search")
        searchComps?.queryItems = [
            URLQueryItem(name: "track_name", value: cleanTitle),
            URLQueryItem(name: "artist_name", value: cleanArtist)
        ]
        if let url = searchComps?.url, let scored = await requestLrcLibSearch(url: url, title: cleanTitle, artist: cleanArtist, expectedDuration: duration) {
            if !scored.synced.isEmpty {
                AppLogger.record(.info, "Lyrics [LRCLIB Search]: \(scored.synced.count) synced lines")
                return LyricsResult(synced: scored.synced, plain: scored.plain, source: "LRCLIB • Synced")
            }
            if bestPlainFallback == nil, let p = scored.plain, !p.isEmpty {
                bestPlainFallback = (p, "LRCLIB")
            }
        }

        // 2b. LRCLIB broad `q` search (helps Bollywood/Hindi/movie tracks where artist string differs)
        var broadComps = URLComponents(string: "https://lrclib.net/api/search")
        broadComps?.queryItems = [URLQueryItem(name: "q", value: "\(cleanTitle) \(cleanArtist)")]
        if let url = broadComps?.url, let broad = await requestLrcLibSearch(url: url, title: cleanTitle, artist: cleanArtist, expectedDuration: duration) {
            if !broad.synced.isEmpty {
                AppLogger.record(.info, "Lyrics [LRCLIB Broad]: \(broad.synced.count) synced lines")
                return LyricsResult(synced: broad.synced, plain: broad.plain, source: "LRCLIB • Synced")
            }
            if bestPlainFallback == nil, let p = broad.plain, !p.isEmpty {
                bestPlainFallback = (p, "LRCLIB")
            }
        }

        // 3. NetEase Cloud Music Synced LRC Fallback (huge global + Bollywood/Hindi/Pop synced catalog)
        if let netease = await fetchNetEaseSyncedLyrics(title: cleanTitle, artist: cleanArtist, expectedDuration: duration) {
            if !netease.synced.isEmpty {
                AppLogger.record(.info, "Lyrics [NetEase]: \(netease.synced.count) synced lines")
                return LyricsResult(synced: netease.synced, plain: netease.plain, source: "NetEase • Synced")
            }
            if bestPlainFallback == nil, let p = netease.plain, !p.isEmpty {
                bestPlainFallback = (p, "NetEase")
            }
        }

        // 4. Native YouTube Music Lyrics Fallback (exact videoID match)
        if let vid = videoID, !vid.isEmpty,
           let ytPlain = await YouTubeMusicService.shared.fetchYTMusicLyrics(videoID: vid),
           !ytPlain.isEmpty {
            AppLogger.record(.info, "Lyrics [YouTube Music Native]: loaded plain lyrics")
            return LyricsResult(synced: [], plain: ytPlain, source: "YouTube Music")
        }

        // 5. Best Plain Fallback from LRCLIB / NetEase
        if let fb = bestPlainFallback {
            return LyricsResult(synced: [], plain: fb.text, source: fb.source)
        }

        // 6. Lyrics.ovh final plain fallback
        if let ovh = await fetchLyricsOvh(title: cleanTitle, artist: cleanArtist), !ovh.isEmpty {
            AppLogger.record(.info, "Lyrics [Lyrics.ovh]: loaded plain lyrics")
            return LyricsResult(synced: [], plain: ovh, source: "Lyrics.ovh")
        }

        return LyricsResult(synced: [], plain: nil, source: nil)
    }

    // MARK: - LRCLIB Helpers
    private func requestLrcLibSingle(url: URL, expectedDuration: TimeInterval) async -> (synced: [SyncedLyricLine], plain: String?)? {
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            let appVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.2.5"
            req.setValue("Sonora/\(appVer) (iOS)", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(LrcLibResponse.self, from: data)
            if expectedDuration > 15, let d = decoded.duration, abs(d - expectedDuration) > 18 {
                return ([], decoded.plainLyrics)
            }
            let synced = parseLRC(decoded.syncedLyrics ?? "")
            if !synced.isEmpty || !(decoded.plainLyrics ?? "").isEmpty {
                return (synced, decoded.plainLyrics)
            }
        } catch {}
        return nil
    }

    private func requestLrcLibSearch(
        url: URL,
        title: String,
        artist: String,
        expectedDuration: TimeInterval
    ) async -> (synced: [SyncedLyricLine], plain: String?)? {
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            let appVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.2.5"
            req.setValue("Sonora/\(appVer) (iOS)", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let items = try JSONDecoder().decode([LrcLibResponse].self, from: data)
            guard !items.isEmpty else { return nil }

            let normTitle = normalizeCompare(title)
            let normArtist = normalizeCompare(artist)

            let ranked: [(item: LrcLibResponse, score: Double, durationDelta: Double)] = items.map { item in
                var score: Double = 0
                let iTitle = normalizeCompare(item.trackName ?? "")
                let iArtist = normalizeCompare(item.artistName ?? "")

                if iTitle == normTitle { score += 50 }
                else if iTitle.contains(normTitle) || normTitle.contains(iTitle) { score += 30 }

                if !normArtist.isEmpty {
                    if iArtist == normArtist { score += 35 }
                    else if iArtist.contains(normArtist) || normArtist.contains(iArtist) { score += 22 }
                }

                let hasSynced = !(item.syncedLyrics ?? "").isEmpty
                if hasSynced { score += 25 }

                var delta: Double = 999
                if expectedDuration > 15, let d = item.duration, d > 15 {
                    delta = abs(d - expectedDuration)
                    if delta <= 3.0 { score += 45 }
                    else if delta <= 7.0 { score += 28 }
                    else if delta <= 14.0 { score += 8 }
                    else if delta <= 25.0 { score -= 18 }
                    else { score -= 60 }
                }
                return (item, score, delta)
            }.sorted { $0.score > $1.score }

            if let bestSynced = ranked.first(where: {
                !($0.item.syncedLyrics ?? "").isEmpty &&
                $0.score >= 40 &&
                (expectedDuration <= 15 || $0.durationDelta <= 22.0)
            }) {
                let parsed = parseLRC(bestSynced.item.syncedLyrics ?? "")
                if !parsed.isEmpty {
                    return (parsed, bestSynced.item.plainLyrics)
                }
            }

            if let bestPlain = ranked.first(where: { !($0.item.plainLyrics ?? "").isEmpty && $0.score >= 25 }) {
                return ([], bestPlain.item.plainLyrics)
            }
        } catch {}
        return nil
    }

    // MARK: - NetEase Cloud Music Synced LRC Fallback
    private func fetchNetEaseSyncedLyrics(
        title: String,
        artist: String,
        expectedDuration: TimeInterval
    ) async -> (synced: [SyncedLyricLine], plain: String?)? {
        var comps = URLComponents(string: "https://music.163.com/api/search/get/web")
        comps?.queryItems = [
            URLQueryItem(name: "s", value: "\(title) \(artist)"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "offset", value: "0"),
            URLQueryItem(name: "limit", value: "8")
        ]
        guard let searchURL = comps?.url else { return nil }

        do {
            var req = URLRequest(url: searchURL)
            req.timeoutInterval = 8
            req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = root["result"] as? [String: Any],
                  let songs = result["songs"] as? [[String: Any]], !songs.isEmpty else {
                return nil
            }

            let normTitle = normalizeCompare(title)
            let normArtist = normalizeCompare(artist)

            var bestSongID: Int? = nil
            var bestScore: Double = -999

            for s in songs {
                guard let sid = s["id"] as? Int else { continue }
                let sName = normalizeCompare(s["name"] as? String ?? "")
                let artistsArr = s["artists"] as? [[String: Any]] ?? []
                let aNames = artistsArr.compactMap { $0["name"] as? String }.joined(separator: " ")
                let normA = normalizeCompare(aNames)
                let durSec = Double(s["duration"] as? Int ?? 0) / 1000.0

                var score: Double = 0
                if sName == normTitle { score += 50 }
                else if sName.contains(normTitle) || normTitle.contains(sName) { score += 28 }

                if !normArtist.isEmpty {
                    if normA.contains(normArtist) || normArtist.contains(normA) { score += 30 }
                }

                if expectedDuration > 15 && durSec > 15 {
                    let delta = abs(durSec - expectedDuration)
                    if delta <= 4.0 { score += 45 }
                    else if delta <= 10.0 { score += 22 }
                    else if delta > 20.0 { score -= 50 }
                }

                if score > bestScore {
                    bestScore = score
                    bestSongID = sid
                }
            }

            guard let songID = bestSongID, bestScore >= 40,
                  let lrcURL = URL(string: "https://music.163.com/api/song/lyric?id=\(songID)&lv=1&kv=1&tv=-1") else {
                return nil
            }

            var lrcReq = URLRequest(url: lrcURL)
            lrcReq.timeoutInterval = 8
            lrcReq.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            let (lData, lResp) = try await URLSession.shared.data(for: lrcReq)
            guard (lResp as? HTTPURLResponse)?.statusCode == 200,
                  let lRoot = try JSONSerialization.jsonObject(with: lData) as? [String: Any],
                  let lrcObj = lRoot["lrc"] as? [String: Any],
                  let lrcText = lrcObj["lyric"] as? String, !lrcText.isEmpty else {
                return nil
            }

            let parsed = parseLRC(lrcText)
            if !parsed.isEmpty {
                let plain = parsed.map(\.text).joined(separator: "\n")
                return (parsed, plain)
            }
        } catch {}
        return nil
    }

    // MARK: - Lyrics.ovh Plain Fallback
    private func fetchLyricsOvh(title: String, artist: String) async -> String? {
        guard let aEnc = artist.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let tEnc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.lyrics.ovh/v1/\(aEnc)/\(tEnc)") else {
            return nil
        }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 7
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let lyrics = json["lyrics"] as? String else {
                return nil
            }
            let cleaned = lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.count > 20 ? cleaned : nil
        } catch {
            return nil
        }
    }

    // MARK: - Query Normalization & Full Multi-Timestamp / Offset LRC Parser
    private func cleanQuery(_ raw: String) -> String {
        var s = raw
        let cutMarkers = [
            "(Official Video)", "(Official Audio)", "(Official Music Video)", "(Lyric Video)",
            "[Official Video]", "[Official Audio]", "[Lyrics]", "(Lyrics)", "(Audio)",
            "(Full Video)", "(Full Audio)", "(From ", "(feat.", "(ft.", "feat.", "ft.",
            " | ", " - Topic", " VEVO"
        ]
        for marker in cutMarkers {
            if let range = s.range(of: marker, options: .caseInsensitive) {
                s = String(s[..<range.lowerBound])
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func primaryArtist(from artist: String) -> String {
        let separators = [",", "&", " x ", " X ", " and ", " • "]
        var out = artist
        for sep in separators {
            if let range = out.range(of: sep) {
                out = String(out[..<range.lowerBound])
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizeCompare(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let timestampRegex = try? NSRegularExpression(pattern: #"\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let offsetRegex = try? NSRegularExpression(pattern: #"\[offset:\s*([+-]?\d+)\s*\]"#, options: .caseInsensitive)

    private func parseLRC(_ lrc: String) -> [SyncedLyricLine] {
        guard let tsRegex = Self.timestampRegex, !lrc.isEmpty else { return [] }

        var globalOffsetSec: Double = 0
        if let offRegex = Self.offsetRegex {
            let nsFull = lrc as NSString
            if let m = offRegex.firstMatch(in: lrc, range: NSRange(location: 0, length: nsFull.length)),
               let ms = Double(nsFull.substring(with: m.range(at: 1))) {
                globalOffsetSec = -ms / 1000.0
            }
        }

        var lines: [SyncedLyricLine] = []
        for rawLine in lrc.components(separatedBy: .newlines) {
            let ns = rawLine as NSString
            let matches = tsRegex.matches(in: rawLine, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }

            guard let lastMatch = matches.last else { continue }
            let textStart = lastMatch.range.location + lastMatch.range.length
            let text = ns.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            let lower = text.lowercased()
            if lower.hasPrefix("作词") || lower.hasPrefix("作曲") || lower.hasPrefix("编曲") {
                continue
            }

            for match in matches {
                let minVal = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let secVal = Double(ns.substring(with: match.range(at: 2))) ?? 0
                var fracVal: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let fracStr = ns.substring(with: match.range(at: 3))
                    let div: Double = fracStr.count == 3 ? 1000.0 : (fracStr.count == 2 ? 100.0 : 10.0)
                    fracVal = (Double(fracStr) ?? 0) / div
                }
                let finalTime = max(0, minVal * 60.0 + secVal + fracVal + globalOffsetSec)
                lines.append(SyncedLyricLine(time: finalTime, text: text))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }
}
