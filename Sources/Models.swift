import Foundation

struct Track: Identifiable, Codable, Hashable {
    let id: String // YouTube 11-char videoId
    let title: String
    let artist: String
    let album: String
    let durationSeconds: TimeInterval
    let artworkURL: String
    let isExplicit: Bool
    let artistBrowseID: String?
    let albumBrowseID: String?

    init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        durationSeconds: TimeInterval = 0,
        artworkURL: String = "",
        isExplicit: Bool = false,
        artistBrowseID: String? = nil,
        albumBrowseID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL
        self.isExplicit = isExplicit
        self.artistBrowseID = artistBrowseID
        self.albumBrowseID = albumBrowseID
    }

    var highResArtworkURL: URL? {
        if artworkURL.contains("lh3.googleusercontent.com") {
            let upgraded = artworkURL
                .replacingOccurrences(of: "=w60-h60", with: "=w600-h600")
                .replacingOccurrences(of: "=w120-h120", with: "=w600-h600")
                .replacingOccurrences(of: "=w226-h226", with: "=w600-h600")
                .replacingOccurrences(of: "=w544-h544", with: "=w600-h600")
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

struct YTCollectionItem: Identifiable, Hashable {
    let id: String // browseId or playlistId
    let title: String
    let subtitle: String
    let artworkURL: String
    let isAlbum: Bool

    var highResArtworkURL: URL? {
        if artworkURL.contains("lh3.googleusercontent.com") {
            let upgraded = artworkURL
                .replacingOccurrences(of: "=w60-h60", with: "=w544-h544")
                .replacingOccurrences(of: "=w120-h120", with: "=w544-h544")
                .replacingOccurrences(of: "=w226-h226", with: "=w544-h544")
            return URL(string: upgraded)
        }
        return URL(string: artworkURL)
    }
}

struct ArtistPageData {
    let name: String
    let subtitle: String
    let artworkURL: URL?
    let topTracks: [Track]
    let albums: [YTCollectionItem]
}

struct HomeSection: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let tracks: [Track]
}

struct SyncedLyricLine: Identifiable, Hashable {
    let id = UUID()
    let time: TimeInterval
    let text: String
}

struct SponsorSegment: Identifiable, Hashable {
    let id = UUID()
    let start: TimeInterval
    let end: TimeInterval
    let category: String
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

enum EQPreset: String, Codable, CaseIterable, Identifiable {
    case flat = "Flat"
    case bassBoost = "Bass Boost"
    case car = "Car Audio"
    case vocal = "Vocal Clarity"
    case lateNight = "Late Night"
    case custom = "Custom"

    var id: String { rawValue }

    // 10 bands: 32, 64, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz (in dB, range -12...12)
    var gains: [Float] {
        switch self {
        case .flat:      return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bassBoost: return [6.5, 5.5, 4.0, 2.0, 0.5, 0, 0.5, 1.0, 1.5, 2.0]
        case .car:       return [5.0, 4.0, 2.0, -1.0, -0.5, 1.0, 2.5, 3.5, 3.0, 2.0]
        case .vocal:     return [-2.0, -1.5, 0, 2.0, 4.0, 4.5, 3.5, 2.0, 0.5, -0.5]
        case .lateNight: return [3.0, 2.5, 1.0, 0, -1.0, -1.0, 0, 1.0, 1.5, 1.0]
        case .custom:    return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        }
    }
}

enum SleepTimerOption: String, CaseIterable, Identifiable {
    case off = "Off"
    case min15 = "15 min"
    case min30 = "30 min"
    case min45 = "45 min"
    case hour1 = "1 hour"
    case endOfTrack = "End of Track"

    var id: String { rawValue }

    var seconds: TimeInterval? {
        switch self {
        case .off: return nil
        case .min15: return 15 * 60
        case .min30: return 30 * 60
        case .min45: return 45 * 60
        case .hour1: return 60 * 60
        case .endOfTrack: return -1
        }
    }
}

struct ResolvedStream {
    let url: URL
    let bitrateLabel: String
    let isHLS: Bool
    let headers: [String: String]
    let sourceName: String
}
