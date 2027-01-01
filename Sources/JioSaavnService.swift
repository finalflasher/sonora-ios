import Foundation
import CommonCrypto

/// Native 320 kbps AAC resolver via JioSaavn public API (DES-ECB decrypt + strict title/artist match)
final class JioSaavnService {
    static let shared = JioSaavnService()
    private init() {}

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 15
        return URLSession(configuration: cfg)
    }()

    private static let desKey = "38346591"

    func resolve320Stream(title: String, artist: String, expectedDuration: TimeInterval) async -> ResolvedStream? {
        let cleanTitle = Self.cleanQueryTitle(title)
        let cleanArtist = Self.cleanArtistName(artist)
        guard !cleanTitle.isEmpty else { return nil }

        let query = cleanArtist.isEmpty ? cleanTitle : "\(cleanTitle) \(cleanArtist)"
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&cc=in&includeMetaTags=1&n=8&p=1&q=\(encoded)") else {
            return nil
        }

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_3_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.jiosaavn.com/", forHTTPHeaderField: "Referer")

            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = root["results"] as? [[String: Any]], !results.isEmpty else {
                return nil
            }

            let targetTitleTokens = Self.tokens(of: cleanTitle)
            let targetArtistTokens = Self.tokens(of: cleanArtist)

            var bestMatch: (url: URL, kbps: Int, score: Double)?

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
                let has320 = ((more?["320kbps"] as? String) ?? (item["320kbps"] as? String) ?? "true").lowercased() == "true"
                let upgradedStr: String
                let kbps: Int
                if has320 {
                    upgradedStr = decrypted
                        .replacingOccurrences(of: "_96.mp4", with: "_320.mp4")
                        .replacingOccurrences(of: "_160.mp4", with: "_320.mp4")
                    kbps = 320
                } else {
                    upgradedStr = decrypted.replacingOccurrences(of: "_96.mp4", with: "_160.mp4")
                    kbps = 160
                }

                let secureStr = upgradedStr.replacingOccurrences(of: "http://", with: "https://")
                guard let streamURL = URL(string: secureStr) else { continue }

                if bestMatch == nil || score > bestMatch!.score {
                    bestMatch = (streamURL, kbps, score)
                }
            }

            guard let winner = bestMatch else { return nil }

            // Fast 1 KB verification probe
            if await probeURL(winner.url) {
                let label = winner.kbps >= 300 ? "320 kbps AAC" : "\(winner.kbps) kbps AAC"
                AppLogger.record(.stream, "VERIFIED [JioSaavn-\(winner.kbps)] -> \(label)")
                return ResolvedStream(
                    url: winner.url,
                    bitrateLabel: label,
                    isHLS: false,
                    headers: ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3_2 like Mac OS X) AppleWebKit/605.1.15"],
                    sourceName: "JioSaavn-\(winner.kbps)",
                    bitrateKbps: winner.kbps,
                    codec: "AAC"
                )
            }
        } catch {
            AppLogger.record(.warn, "JioSaavn lookup skipped: \(error.localizedDescription)")
        }
        return nil
    }

    private func probeURL(_ url: URL) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 6
        req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            return (code == 200 || code == 206) && !data.isEmpty
        } catch {
            return false
        }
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
