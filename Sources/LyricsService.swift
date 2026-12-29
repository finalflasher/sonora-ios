import Foundation

final class LyricsService {
    static let shared = LyricsService()
    private init() {}

    struct LrcLibResponse: Decodable {
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    func fetchLyrics(title: String, artist: String, duration: TimeInterval) async -> (synced: [SyncedLyricLine], plain: String?) {
        let cleanTitle = cleanQuery(title)
        let cleanArtist = cleanQuery(artist)

        var comps = URLComponents(string: "https://lrclib.net/api/get")
        comps?.queryItems = [
            URLQueryItem(name: "track_name", value: cleanTitle),
            URLQueryItem(name: "artist_name", value: cleanArtist),
            duration > 10 ? URLQueryItem(name: "duration", value: "\(Int(duration))") : nil
        ].compactMap { $0 }

        if let url = comps?.url, let result = await requestSingle(url: url) {
            return result
        }

        // Fallback search endpoint
        var searchComps = URLComponents(string: "https://lrclib.net/api/search")
        searchComps?.queryItems = [
            URLQueryItem(name: "q", value: "\(cleanTitle) \(cleanArtist)")
        ]
        if let url = searchComps?.url, let result = await requestSearch(url: url) {
            return result
        }

        return ([], nil)
    }

    private func requestSingle(url: URL) async -> (synced: [SyncedLyricLine], plain: String?)? {
        do {
            var req = URLRequest(url: url)
            req.setValue("Sonora/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(LrcLibResponse.self, from: data)
            let synced = parseLRC(decoded.syncedLyrics ?? "")
            if !synced.isEmpty || !(decoded.plainLyrics ?? "").isEmpty {
                return (synced, decoded.plainLyrics)
            }
        } catch {}
        return nil
    }

    private func requestSearch(url: URL) async -> (synced: [SyncedLyricLine], plain: String?)? {
        do {
            var req = URLRequest(url: url)
            req.setValue("Sonora/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let items = try JSONDecoder().decode([LrcLibResponse].self, from: data)
            if let best = items.first(where: { !($0.syncedLyrics ?? "").isEmpty }) ?? items.first {
                return (parseLRC(best.syncedLyrics ?? ""), best.plainLyrics)
            }
        } catch {}
        return nil
    }

    private func cleanQuery(_ raw: String) -> String {
        var s = raw
        let removals = ["(Official Video)", "(Official Audio)", "(Lyric Video)", "[Official Video]", "(From ", "ft.", "feat."]
        for r in removals {
            if let range = s.range(of: r, options: .caseInsensitive) {
                s = String(s[..<range.lowerBound])
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let lrcRegex = try? NSRegularExpression(pattern: #"\[(\d{2}):(\d{2})(?:\.(\d{2,3}))?\]\s*(.*)"#)

    private func parseLRC(_ lrc: String) -> [SyncedLyricLine] {
        var lines: [SyncedLyricLine] = []
        guard let regex = Self.lrcRegex else { return [] }

        for rawLine in lrc.components(separatedBy: .newlines) {
            let ns = rawLine as NSString
            guard let match = regex.firstMatch(in: rawLine, range: NSRange(location: 0, length: ns.length)) else {
                continue
            }
            let minVal = Double(ns.substring(with: match.range(at: 1))) ?? 0
            let secVal = Double(ns.substring(with: match.range(at: 2))) ?? 0
            var fracVal: Double = 0
            if match.range(at: 3).location != NSNotFound {
                let fracStr = ns.substring(with: match.range(at: 3))
                fracVal = (Double(fracStr) ?? 0) / (fracStr.count == 3 ? 1000.0 : 100.0)
            }
            let text = ns.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty {
                lines.append(SyncedLyricLine(time: minVal * 60 + secVal + fracVal, text: text))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }
}
