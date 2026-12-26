import Foundation

final class SponsorBlockService {
    static let shared = SponsorBlockService()
    private init() {}

    private struct RawSegment: Decodable {
        let segment: [Double]
        let category: String
    }

    func fetchSegments(videoID: String) async -> [SponsorSegment] {
        var comps = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments")
        comps?.queryItems = [
            URLQueryItem(name: "videoID", value: videoID),
            URLQueryItem(name: "categories", value: "[\"music_offtopic\",\"intro\",\"outro\",\"sponsor\",\"selfpromo\"]")
        ]
        guard let url = comps?.url else { return [] }

        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 5
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return [] }
            let raw = try JSONDecoder().decode([RawSegment].self, from: data)
            let parsed = raw.compactMap { item -> SponsorSegment? in
                guard item.segment.count == 2, item.segment[1] > item.segment[0] + 1.0 else { return nil }
                return SponsorSegment(start: item.segment[0], end: item.segment[1], category: item.category)
            }.sorted { $0.start < $1.start }

            if !parsed.isEmpty {
                AppLogger.record(.net, "SponsorBlock found \(parsed.count) segment(s) for \(videoID)")
            }
            return parsed
        } catch {
            return []
        }
    }
}
