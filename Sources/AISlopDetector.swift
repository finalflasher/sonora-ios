import Foundation

/// Immutable metadata context gathered from InnerTube responses (immediate) and optional async enrichment.
struct TrackAISignalsContext: Sendable {
    let track: Track
    let isTopicChannel: Bool
    let releaseYear: Int?
    let channelName: String?

    init(
        track: Track,
        isTopicChannel: Bool = false,
        releaseYear: Int? = nil,
        channelName: String? = nil
    ) {
        self.track = track
        self.isTopicChannel = isTopicChannel
        self.releaseYear = releaseYear
        self.channelName = channelName
    }
}

/// Non-blocking async enrichment fetched from YouTube `/player` metadata and cached per videoID/artist.
struct TrackAIEnrichment: Sendable {
    let videoID: String
    let author: String?
    let description: String?
    let keywords: [String]
    let viewCount: Int?
    let releaseYear: Int?
    let labelOrDistributor: String?
    let isAlteredOrSyntheticContent: Bool
    let isTopicAuthor: Bool
}

struct ArtistReleaseProfile: Sendable {
    let normalizedArtist: String
    let recentTrackCount: Int
    let latestReleaseYear: Int?
}

struct AISignalContribution: Sendable, Equatable {
    let id: String
    let weight: Int
    let isHard: Bool
    let detail: String
}

struct AISlopAssessment: Sendable, Equatable {
    let score: Int
    let threshold: Int
    let shouldSkip: Bool
    let signals: [AISignalContribution]

    var summaryLine: String {
        let parts = signals.map { "\($0.id)(+\($0.weight))" }.joined(separator: ", ")
        return "score=\(score)/\(threshold) [\(parts.isEmpty ? "none" : parts)]"
    }
}

/// Centralised multi-signal AI-slop scoring engine used across all radio-queue paths.
/// Precision-calibrated: single weak/soft signals (including an artist/label name alone) never reach threshold.
final class AISlopDetector: @unchecked Sendable {
    static let shared = AISlopDetector()
    static let skipThreshold: Int = 100

    private let lock = NSLock()
    private var contextCache: [String: TrackAISignalsContext] = [:]
    private var enrichmentCache: [String: TrackAIEnrichment] = [:]
    private var artistProfileCache: [String: ArtistReleaseProfile] = [:]

    // Hard signal patterns (word-boundary matched on normalized text)
    private let hardPlatformRegexes: [(String, NSRegularExpression)]
    private let hardTagRegexes: [(String, NSRegularExpression)]
    private let nearHardDistributorTokens: [String]

    // Soft signal patterns (corroboration required — none reaches threshold alone)
    private let flaggedSlopImprints: [String] = [
        "salt vanilla",
        "velvet sundown",
        "the velvet sundown",
        "deep hush voyage",
        "cosmic black cat"
    ]

    private let genericSlopTitles: Set<String> = [
        "our way", "golden hour", "neon heart", "on my mind", "in my mind",
        "midnight shadows", "velvet night", "broken wings", "fading lights",
        "electric dreams", "silent echoes", "crimson sky", "chasing shadows",
        "let me be", "i stay", "i carry you", "find you again",
        "give me one more day", "wings of silence", "the last blue hour"
    ]

    private let softCoverVariantRegexes: [NSRegularExpression]

    private init() {
        let platformTerms: [(String, String)] = [
            ("suno", #"\bsuno(?:\s+ai)?\b"#),
            ("udio", #"\budio(?:\s+ai)?\b"#),
            ("boomy", #"\bboomy\b"#),
            ("mubert", #"\bmubert\b"#),
            ("soundraw", #"\bsoundraw\b"#),
            ("aiva", #"\baiva\b"#),
            ("riffusion", #"\briffusion\b"#),
            ("stable_audio", #"\bstable\s+audio\b"#),
            ("musicgen", #"\bmusicgen\b"#),
            ("rvc", #"\brvc(?:\s+(?:cover|v2|model|voice))?\b"#),
            ("so_vits", #"\bso[\s\-]?vits\b"#),
            ("weights_gg", #"\bweights\.gg\b"#)
        ]
        self.hardPlatformRegexes = platformTerms.compactMap { name, pat in
            guard let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { return nil }
            return (name, rx)
        }

        let tagTerms: [(String, String)] = [
            ("ai_cover", #"\bai\s+cover\b"#),
            ("ai_voice", #"\bai\s+voice(?:s)?\b"#),
            ("ai_generated", #"\bai[\s\-]+generated\b|\bgenerated\s+(?:by|with)\s+ai\b|\bmade\s+with\s+ai\b"#),
            ("ai_song", #"\bai\s+(?:song|music|track|version|remix|singer|vocal|vocals|parody)\b"#),
            ("voice_clone", #"\bvoice\s+clone\b|\bcloned\s+voice\b|\bsynthetic\s+vocals?\b"#),
            ("bracketed_ai", #"(?:^|[\s(\[#])ai(?:[\s)\]#]|$)"#),
            ("ai_hashtag", #"#(?:aimusic|aisong|aicover|aigenerated|sunoai|udioai)\b"#)
        ]
        self.hardTagRegexes = tagTerms.compactMap { name, pat in
            guard let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { return nil }
            return (name, rx)
        }

        self.nearHardDistributorTokens = [
            "boomy corporation", "suno inc", "udio", "mubert", "soundraw"
        ]

        let softCoverPats = [
            #"\bin\s+the\s+style\s+of\b"#,
            #"\bvocal\s+clone\b"#,
            #"\bfan\s+made\s+ai\b"#,
            #"\bsung\s+by\s+ai\b"#
        ]
        self.softCoverVariantRegexes = softCoverPats.compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
        }
    }

    // MARK: - Cache Management

    func registerContext(_ ctx: TrackAISignalsContext) {
        lock.lock()
        contextCache[ctx.track.id] = ctx
        lock.unlock()
    }

    func cachedContext(for track: Track) -> TrackAISignalsContext {
        lock.lock()
        let existing = contextCache[track.id]
        lock.unlock()
        return existing ?? TrackAISignalsContext(track: track)
    }

    func storeEnrichment(_ enrichment: TrackAIEnrichment) {
        lock.lock()
        enrichmentCache[enrichment.videoID] = enrichment
        lock.unlock()
    }

    func cachedEnrichment(for videoID: String) -> TrackAIEnrichment? {
        lock.lock()
        defer { lock.unlock() }
        return enrichmentCache[videoID]
    }

    func storeArtistProfile(_ profile: ArtistReleaseProfile) {
        lock.lock()
        artistProfileCache[profile.normalizedArtist] = profile
        lock.unlock()
    }

    func cachedArtistProfile(for artist: String) -> ArtistReleaseProfile? {
        let key = Self.normalizeText(artist)
        guard !key.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return artistProfileCache[key]
    }

    // MARK: - Core Multi-Signal Scoring

    func evaluate(
        track: Track,
        enrichment overrideEnrichment: TrackAIEnrichment? = nil,
        artistProfile overrideArtistProfile: ArtistReleaseProfile? = nil
    ) -> AISlopAssessment {
        let ctx = cachedContext(for: track)
        return evaluate(
            context: ctx,
            enrichment: overrideEnrichment ?? cachedEnrichment(for: track.id),
            artistProfile: overrideArtistProfile ?? cachedArtistProfile(for: track.artist)
        )
    }

    func evaluate(
        context: TrackAISignalsContext,
        enrichment: TrackAIEnrichment? = nil,
        artistProfile: ArtistReleaseProfile? = nil
    ) -> AISlopAssessment {
        let track = context.track
        let normTitle = Self.normalizeText(track.title)
        let normArtist = Self.normalizeText(track.artist)
        let normAlbum = Self.normalizeText(track.album)
        let normChannel = Self.normalizeText(context.channelName ?? enrichment?.author ?? "")
        let normDesc = Self.normalizeText(enrichment?.description ?? "")
        let normKeywords = Self.normalizeText((enrichment?.keywords ?? []).joined(separator: " "))
        let normLabel = Self.normalizeText(enrichment?.labelOrDistributor ?? "")

        let primarySurface = [normTitle, normArtist, normAlbum, normChannel].filter { !$0.isEmpty }.joined(separator: " ")
        let fullSurface = [primarySurface, normDesc, normKeywords].filter { !$0.isEmpty }.joined(separator: " ")

        var signals: [AISignalContribution] = []

        // 1. HARD: Explicit AI platform credit (Suno, Udio, RVC, Boomy, etc.)
        if let matched = firstMatch(in: fullSurface, regexes: hardPlatformRegexes) {
            signals.append(AISignalContribution(
                id: "explicit_ai_platform_credit",
                weight: 100,
                isHard: true,
                detail: matched
            ))
        }

        // 2. HARD: Explicit AI cover / voice clone / AI generated tag
        let rawTagSurface = [track.title, track.artist, track.album, context.channelName ?? "", enrichment?.description ?? ""]
            .joined(separator: " ")
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
        if let matched = firstMatch(in: rawTagSurface, regexes: hardTagRegexes) {
            signals.append(AISignalContribution(
                id: "explicit_ai_label_tag",
                weight: 100,
                isHard: true,
                detail: matched
            ))
        }

        // 3. HARD: YouTube synthetic / altered content disclosure
        if enrichment?.isAlteredOrSyntheticContent == true {
            signals.append(AISignalContribution(
                id: "youtube_synthetic_disclosure",
                weight: 100,
                isHard: true,
                detail: "synthetic_content_flag"
            ))
        }

        // 4. NEAR-HARD: Known AI-music-only distributor / platform credit
        if !normLabel.isEmpty,
           let matchedDist = nearHardDistributorTokens.first(where: { normLabel.contains($0) }) {
            signals.append(AISignalContribution(
                id: "known_ai_distributor_credit",
                weight: 85,
                isHard: true,
                detail: matchedDist
            ))
        }

        // 5. SOFT (+45): Known AI-slop project / imprint (corroboration required; never skips alone)
        if let matchedImprint = flaggedSlopImprints.first(where: {
            Self.containsWholePhrase(normArtist, phrase: $0) || Self.containsWholePhrase(normChannel, phrase: $0)
        }) {
            signals.append(AISignalContribution(
                id: "flagged_ai_slop_imprint",
                weight: 45,
                isHard: false,
                detail: matchedImprint
            ))
        }

        // 6. SOFT (+20): Auto-generated Topic channel without official artist browse ID
        let isTopic = context.isTopicChannel || (enrichment?.isTopicAuthor ?? false)
        let hasOfficialArtistID = !(track.artistBrowseID ?? "").isEmpty
        if isTopic && !hasOfficialArtistID {
            signals.append(AISignalContribution(
                id: "topic_channel_no_official_artist",
                weight: 20,
                isHard: false,
                detail: "topic_without_artist_id"
            ))
        }

        // 7. SOFT (+25): Micro-audience very recent Topic/auto-distributed release
        let year = enrichment?.releaseYear ?? context.releaseYear
        if let year, year >= 2025, let views = enrichment?.viewCount, views < 5_000, isTopic {
            signals.append(AISignalContribution(
                id: "micro_audience_recent_release",
                weight: 25,
                isHard: false,
                detail: "year=\(year),views=\(views)"
            ))
        }

        // 8. SOFT (+35): Bulk release flood anomaly (cached artist profile)
        if let profile = artistProfile,
           profile.recentTrackCount >= 8,
           (profile.latestReleaseYear ?? 0) >= 2025,
           (enrichment?.viewCount ?? 0) < 15_000 {
            signals.append(AISignalContribution(
                id: "bulk_release_flood_anomaly",
                weight: 35,
                isHard: false,
                detail: "recent_tracks=\(profile.recentTrackCount)"
            ))
        }

        // 9. SOFT (+25): SEO / mood-farm hashtag stuffing in description
        if let rawDesc = enrichment?.description, !rawDesc.isEmpty {
            let hashtagCount = rawDesc.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("#") && $0.count > 2 }.count
            if hashtagCount >= 6 {
                signals.append(AISignalContribution(
                    id: "slop_hashtag_stuffing",
                    weight: 25,
                    isHard: false,
                    detail: "hashtags=\(hashtagCount)"
                ))
            }
        }

        // 10. SOFT (+15): Generic AI-slop title phrasing
        if genericSlopTitles.contains(normTitle) {
            signals.append(AISignalContribution(
                id: "generic_ai_title_phrasing",
                weight: 15,
                isHard: false,
                detail: normTitle
            ))
        }

        // 11. SOFT (+25): Soft cover/clone phrasing variant
        if softCoverVariantRegexes.contains(where: {
            let range = NSRange(primarySurface.startIndex..., in: primarySurface)
            return $0.firstMatch(in: primarySurface, range: range) != nil
        }) {
            signals.append(AISignalContribution(
                id: "cover_clone_phrasing_variant",
                weight: 25,
                isHard: false,
                detail: "soft_clone_phrase"
            ))
        }

        // 12. WEAK SOFT (+10): Suspicious uniform/short clip duration band (no album context)
        let dur = track.durationSeconds
        if normAlbum.isEmpty && ((dur >= 60 && dur <= 135) || (dur >= 238 && dur <= 242)) {
            signals.append(AISignalContribution(
                id: "suspicious_duration_band",
                weight: 10,
                isHard: false,
                detail: "\(Int(dur))s"
            ))
        }

        // 13. WEAK SOFT (+10): Missing album & copyright/label metadata on enriched track
        if enrichment != nil && normAlbum.isEmpty && normLabel.isEmpty {
            signals.append(AISignalContribution(
                id: "missing_album_and_label",
                weight: 10,
                isHard: false,
                detail: "no_album_or_label"
            ))
        }

        let total = signals.reduce(0) { $0 + $1.weight }
        return AISlopAssessment(
            score: total,
            threshold: Self.skipThreshold,
            shouldSkip: total >= Self.skipThreshold,
            signals: signals
        )
    }

    func shouldSkip(track: Track) -> Bool {
        evaluate(track: track).shouldSkip
    }

    // MARK: - Normalization Helpers

    static func normalizeText(_ raw: String) -> String {
        let folded = raw
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == " " {
                return Character(scalar)
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func containsWholePhrase(_ haystack: String, phrase: String) -> Bool {
        guard !haystack.isEmpty, !phrase.isEmpty else { return false }
        return " \(haystack) ".contains(" \(phrase) ")
    }

    private func firstMatch(in text: String, regexes: [(String, NSRegularExpression)]) -> String? {
        guard !text.isEmpty else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for (name, rx) in regexes {
            if rx.firstMatch(in: text, range: range) != nil {
                return name
            }
        }
        return nil
    }
}
