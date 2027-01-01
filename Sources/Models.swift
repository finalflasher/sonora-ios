import Foundation

enum ArtworkURLUpgrader {
    private static let whRegex = try? NSRegularExpression(pattern: "=w\\d+-h\\d+[^\\s]*")
    private static let sRegex = try? NSRegularExpression(pattern: "=s\\d+[^\\s]*")

    static func upgrade(_ raw: String, videoID: String? = nil) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("lh3.googleusercontent.com") || trimmed.contains("yt3.ggpht.com") || trimmed.contains("googleusercontent.com") {
            var s = trimmed
            let range = NSRange(s.startIndex..., in: s)
            if let regex = whRegex, regex.firstMatch(in: s, range: range) != nil {
                s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "=w1200-h1200-l90-rj")
            } else if let regex = sRegex, regex.firstMatch(in: s, range: range) != nil {
                s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "=w1200-h1200-l90-rj")
            }
            if s == trimmed, let eqIdx = trimmed.lastIndex(of: "=") {
                s = String(trimmed[..<eqIdx]) + "=w1200-h1200-l90-rj"
            }
            return URL(string: s)
        }
        if trimmed.contains("i.ytimg.com/vi/") {
            let upgraded = trimmed
                .replacingOccurrences(of: "/default.jpg", with: "/maxresdefault.jpg")
                .replacingOccurrences(of: "/mqdefault.jpg", with: "/maxresdefault.jpg")
                .replacingOccurrences(of: "/hqdefault.jpg", with: "/maxresdefault.jpg")
                .replacingOccurrences(of: "/sddefault.jpg", with: "/maxresdefault.jpg")
            return URL(string: upgraded)
        }
        if !trimmed.isEmpty, let u = URL(string: trimmed) {
            return u
        }
        if let vid = videoID, !vid.isEmpty {
            return URL(string: "https://i.ytimg.com/vi/\(vid)/maxresdefault.jpg")
        }
        return nil
    }
}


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
        ArtworkURLUpgrader.upgrade(artworkURL, videoID: id)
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
        ArtworkURLUpgrader.upgrade(artworkURL)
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

enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one
}

enum SearchFilter: String, CaseIterable, Identifiable {
    case songs = "Songs"
    case all = "Top Results"

    var id: String { rawValue }
}

enum EQPreset: String, Codable, CaseIterable, Identifiable {
    case flat = "Flat"
    case dolbyDynamic = "Dolby Dynamic"
    case dolbyCinema = "Dolby Cinema"
    case bassBoost = "Deep Bass"
    case vocal = "Vocal Clarity"
    case studioRef = "Studio Ref"
    case car = "Car Audio"
    case lateNight = "Late Night"
    case custom = "Custom"

    var id: String { rawValue }

    // 10 bands: 32, 64, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz (in dB, range -12...12)
    var gains: [Float] {
        switch self {
        case .flat:         return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .dolbyDynamic: return [4.5, 3.8, 2.2, 0.5, -0.5, 0.8, 2.4, 3.4, 3.8, 3.0]
        case .dolbyCinema:  return [5.5, 4.5, 2.5, 0.0, -1.0, 1.2, 2.8, 3.0, 2.5, 2.0]
        case .bassBoost:    return [6.5, 5.5, 4.0, 1.8, 0.0, 0.0, 0.8, 1.5, 2.0, 2.0]
        case .vocal:        return [-1.5, -1.0, 0.0, 1.5, 3.5, 4.5, 3.5, 2.0, 1.0, 0.0]
        case .studioRef:    return [1.5, 1.0, 0.5, 0.0, 0.0, 0.5, 1.0, 1.5, 1.5, 1.0]
        case .car:          return [5.0, 4.0, 2.0, -1.0, -0.5, 1.0, 2.5, 3.5, 3.0, 2.0]
        case .lateNight:    return [3.0, 2.5, 1.0, 0.0, -0.5, -0.5, 0.5, 1.0, 1.5, 1.0]
        case .custom:       return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        }
    }
}

struct DeviceEQProfile: Codable, Equatable, Sendable {
    var preset: EQPreset
    var bandGains: [Float]
    var bassBoostAmount: Double
    var deviceName: String?

    static let flat = DeviceEQProfile(
        preset: .flat,
        bandGains: EQPreset.flat.gains,
        bassBoostAmount: 0.0,
        deviceName: nil
    )

    var normalized: DeviceEQProfile {
        let validGains: [Float]
        if bandGains.count == 10 {
            validGains = bandGains.map { max(-12, min(12, $0.isFinite ? $0 : 0)) }
        } else {
            validGains = preset.gains
        }
        let validBass = bassBoostAmount.isFinite ? max(0.0, min(8.0, bassBoostAmount)) : 0.0
        return DeviceEQProfile(
            preset: preset,
            bandGains: validGains,
            bassBoostAmount: validBass,
            deviceName: deviceName
        )
    }
}

struct AudioOutputDescriptor: Equatable, Sendable {
    let key: String
    let displayName: String
    let iconName: String
    let isBuiltInSpeaker: Bool

    static let builtInSpeakerKey = "builtin:speaker"
    static let builtInDefault = AudioOutputDescriptor(
        key: builtInSpeakerKey,
        displayName: "iPhone Speaker",
        iconName: "iphone",
        isBuiltInSpeaker: true
    )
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

struct AudioQualityInfo: Equatable, Sendable {
    let bitrateKbps: Int?
    let codec: String?

    static let unknown = AudioQualityInfo(bitrateKbps: nil, codec: nil)

    var isKnown: Bool {
        (bitrateKbps ?? 0) > 0
    }

    var displayText: String {
        if let kbps = bitrateKbps, kbps > 0 {
            if let codec, !codec.isEmpty {
                return "\(kbps) kbps \(codec)"
            }
            return "\(kbps) kbps"
        }
        return "—"
    }

    var accessibilityText: String {
        if let kbps = bitrateKbps, kbps > 0 {
            if let codec, !codec.isEmpty {
                return "Audio quality, \(kbps) kilobits per second, \(codec)"
            }
            return "Audio quality, \(kbps) kilobits per second"
        }
        return "Audio quality, determining bitrate"
    }
}

struct ResolvedStream {
    let url: URL
    let bitrateLabel: String
    let isHLS: Bool
    let headers: [String: String]
    let sourceName: String
    let bitrateKbps: Int?
    let codec: String?

    init(
        url: URL,
        bitrateLabel: String,
        isHLS: Bool,
        headers: [String: String],
        sourceName: String,
        bitrateKbps: Int? = nil,
        codec: String? = nil
    ) {
        self.url = url
        self.bitrateLabel = bitrateLabel
        self.isHLS = isHLS
        self.headers = headers
        self.sourceName = sourceName
        self.bitrateKbps = bitrateKbps
        self.codec = codec
    }
}

struct PersistedPlaybackState: Codable, Sendable {
    var version: Int
    var currentTrack: Track
    var position: TimeInterval
    var duration: TimeInterval
    var queue: [Track]
    var currentIndex: Int
    var wasPlaying: Bool
    var repeatMode: RepeatMode
    var isShuffleEnabled: Bool
    var isRadioMixActive: Bool
    var radioTrackIDs: [String]? = nil
    var savedAt: Date
}
