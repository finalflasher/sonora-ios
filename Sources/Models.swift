import Foundation

struct Track: Identifiable, Codable, Hashable {
    let id: String // YouTube 11-char videoId
    let title: String
    let artist: String
    let album: String
    let durationSeconds: TimeInterval
    let artworkURL: String
    let isExplicit: Bool

    init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        durationSeconds: TimeInterval = 0,
        artworkURL: String = "",
        isExplicit: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL
        self.isExplicit = isExplicit
    }

    var highResArtworkURL: URL? {
        if artworkURL.contains("lh3.googleusercontent.com") {
            let upgraded = artworkURL
                .replacingOccurrences(of: "=w60-h60", with: "=w544-h544")
                .replacingOccurrences(of: "=w120-h120", with: "=w544-h544")
                .replacingOccurrences(of: "=w226-h226", with: "=w544-h544")
            return URL(string: upgraded)
        }
        if !artworkURL.isEmpty, let u = URL(string: artworkURL) {
            return u
        }
        return URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
    }

    var formattedDuration: String {
        guard durationSeconds > 0 else { return "" }
        let total = Int(durationSeconds)
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

struct UserPlaylist: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var trackIDs: [String]
    var createdAt: Date = Date()
}

struct HomeSection: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let tracks: [Track]
}

struct MoodCategory: Identifiable {
    let id = UUID()
    let title: String
    let query: String
    let icon: String
    let gradientHex: [String]
}

struct SyncedLyricLine: Identifiable, Hashable {
    let id = UUID()
    let time: TimeInterval
    let text: String
}

enum RepeatMode: String, Codable, CaseIterable {
    case off
    case all
    case one
}

enum SearchFilter: String, CaseIterable, Identifiable {
    case songs = "Songs"
    case videos = "Videos"
    case all = "Top Results"

    var id: String { rawValue }
}

struct ResolvedStream {
    let url: URL
    let bitrateLabel: String
    let isHLS: Bool
    let headers: [String: String]
    let sourceName: String
}
