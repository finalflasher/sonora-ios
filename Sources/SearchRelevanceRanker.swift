import Foundation

// MARK: - Search Relevance Ranker

/// Centralised, deterministic, thread-safe relevance ranker for song search results.
///
/// Design goals:
/// 1. Exact normalised title + exact normalised artist match (in either word order, e.g.
///    "reflections misterwives" or "misterwives reflections", including compound spacing
///    variants like "mister wives" <-> "misterwives") always ranks first above same-artist
///    different-title songs, same-title different-artist songs, remixes/live/covers (unless
///    explicitly requested), and popularity/upstream ordering.
/// 2. Preserves upstream order cleanly as the tie-breaker for artist-only queries,
///    title-only ties, and no-match / unrelated queries.
/// 3. Pure, stateless, Sendable, and deterministic (never reshuffles on re-render).
enum SearchRelevanceRanker: Sendable {

    struct ScoredTrack: Sendable {
        let track: Track
        let score: Int
        let tier: Tier
        let isStudioExactTitleArtist: Bool
        let upstreamIndex: Int
    }

    enum Tier: String, Sendable {
        case exactTitleAndArtist
        case exactTitleOrArtistWithPartnerMatch
        case exactTitleOnly
        case allTokensCovered
        case partialOrFuzzyMatch
        case upstreamFallback
    }

    // MARK: - Scoring Constants

    private enum Weight {
        static let exactTitleAndArtist = 10_000
        static let exactTitleAndPartialArtist = 6_800
        static let exactArtistAndTitleTokens = 6_500
        static let exactTitleOnly = 5_500
        static let exactArtistOnly = 4_800
        static let allTokensBothFields = 4_600
        static let allTokensSingleField = 4_000
        static let fuzzyTitleWithExactArtist = 4_200
        static let partialBase = 500
        static let partialMaxSpan = 2_500

        static let studioCleanBonus = 400
        static let requestedVersionBonus = 800
        static let officialArtistBonus = 150
        static let albumAndDurationBonus = 50

        static let unrequestedHeavyVariantPenalty = -2_200 // cover, karaoke, tribute, instrumental, 8-bit, lullaby
        static let unrequestedLightVariantPenalty = -1_600 // live, remix, acoustic, unplugged, slowed, sped up, nightcore, mashup, demo
    }

    private static let heavyVariantKeywords: [String] = [
        "cover", "karaoke", "tribute", "instrumental", "piano version",
        "8-bit", "8 bit", "lullaby", "ringtone", "music box", "in the style of",
        "originally performed by", "made famous by"
    ]

    private static let lightVariantKeywords: [String] = [
        "live", "remix", "acoustic", "unplugged", "slowed", "sped up",
        "speed up", "nightcore", "mashup", "demo", "radio edit", "club mix",
        "extended mix", "vip mix", "bootleg", "reverb", "session", "stripped"
    ]

    // MARK: - Public API

    /// Deterministically ranks song search results against `query`.
    /// Never resurrects filtered tracks; caller applies `isPureAudioSong` and `filterAI` before ranking.
    static func rank(tracks: [Track], for query: String) -> [Track] {
        scoreAll(tracks: tracks, for: query).map(\.track)
    }

    /// Returns true if `tracks` already contains an exact studio Title + Artist match for `query`.
    static func hasExactStudioTitleArtistMatch(in tracks: [Track], for query: String) -> Bool {
        scoreAll(tracks: tracks, for: query).contains { $0.isStudioExactTitleArtist }
    }

    /// Detailed scoring entry point (used internally and for audit/testing).
    static func scoreAll(tracks: [Track], for query: String) -> [ScoredTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !tracks.isEmpty else {
            return tracks.enumerated().map {
                ScoredTrack(track: $0.element, score: 0, tier: .upstreamFallback, isStudioExactTitleArtist: false, upstreamIndex: $0.offset)
            }
        }

        let normQuery = normalize(trimmed)
        let queryTokens = tokenize(normQuery)
        guard !queryTokens.isEmpty else {
            return tracks.enumerated().map {
                ScoredTrack(track: $0.element, score: 0, tier: .upstreamFallback, isStudioExactTitleArtist: false, upstreamIndex: $0.offset)
            }
        }

        let queryCompact = compact(normQuery)
        let requestedVariants = matchedVariantKeywords(in: normQuery)

        let scored: [ScoredTrack] = tracks.enumerated().map { idx, track in
            scoreTrack(
                track,
                upstreamIndex: idx,
                normQuery: normQuery,
                queryCompact: queryCompact,
                queryTokens: queryTokens,
                requestedVariants: requestedVariants
            )
        }

        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.upstreamIndex < rhs.upstreamIndex
        }
    }

    // MARK: - Track Scoring

    private static func scoreTrack(
        _ track: Track,
        upstreamIndex: Int,
        normQuery: String,
        queryCompact: String,
        queryTokens: [String],
        requestedVariants: Set<String>
    ) -> ScoredTrack {
        let rawTitleNorm = normalize(track.title)
        let baseTitleNorm = stripVersionAndFeaturing(from: track.title)
        let rawArtistNorm = normalize(track.artist)
        let baseArtistNorm = stripFeaturing(from: track.artist)

        let titleBaseCompact = compact(baseTitleNorm)
        let titleRawCompact = compact(rawTitleNorm)
        let artistBaseCompact = compact(baseArtistNorm)
        let artistRawCompact = compact(rawArtistNorm)

        let titleTokens = Set(tokenize(baseTitleNorm) + tokenize(rawTitleNorm))
        let artistTokens = Set(tokenize(baseArtistNorm) + tokenize(rawArtistNorm))
        let combinedTokens = titleTokens.union(artistTokens)

        let trackVariants = matchedVariantKeywords(in: rawTitleNorm)
            .union(matchedVariantKeywords(in: rawArtistNorm))
        let unrequestedHeavy = trackVariants.contains { heavyVariantKeywords.contains($0) && !requestedVariants.contains($0) }
        let unrequestedLight = trackVariants.contains { lightVariantKeywords.contains($0) && !requestedVariants.contains($0) }
        let matchedRequestedVariant = !requestedVariants.isEmpty && !requestedVariants.isDisjoint(with: trackVariants)
        let isCleanStudio = !unrequestedHeavy && !unrequestedLight

        var baseScore = 0
        var tier: Tier = .upstreamFallback
        var isExactTitleArtist = false

        // Strip explicitly requested version keywords (e.g. "live", "remix") when partitioning
        // title vs artist so "reflections misterwives live" still hits exact title+artist on
        // "Reflections (Live)" — MisterWives.
        let requestedVariantTokenSet: Set<String> = Set(
            requestedVariants.flatMap { tokenize(normalize($0)) }
        )
        let strippedCoreTokens = queryTokens.filter { !requestedVariantTokenSet.contains($0) }
        let partitionTokens = strippedCoreTokens.count >= 2 ? strippedCoreTokens : queryTokens

        // 1. Multi-token query: test every contiguous partition (left | right) in both directions:
        //    (title, artist) and (artist, title). Order of title & artist in the query never matters.
        if partitionTokens.count >= 2 {
            var bestPartitionScore = 0
            var bestPartitionTier: Tier = .upstreamFallback
            var foundExactPair = false

            for split in 1..<partitionTokens.count {
                let leftTokens = Array(partitionTokens[0..<split])
                let rightTokens = Array(partitionTokens[split..<partitionTokens.count])

                let evaluations: [(titlePart: [String], artistPart: [String])] = [
                    (leftTokens, rightTokens),
                    (rightTokens, leftTokens)
                ]

                for (tPart, aPart) in evaluations {
                    let tExact = isExactFieldMatch(tokens: tPart, baseNorm: baseTitleNorm, rawNorm: rawTitleNorm, baseCompact: titleBaseCompact, rawCompact: titleRawCompact)
                    let aExact = isExactFieldMatch(tokens: aPart, baseNorm: baseArtistNorm, rawNorm: rawArtistNorm, baseCompact: artistBaseCompact, rawCompact: artistRawCompact)

                    if tExact && aExact {
                        bestPartitionScore = max(bestPartitionScore, Weight.exactTitleAndArtist)
                        bestPartitionTier = .exactTitleAndArtist
                        foundExactPair = true
                        continue
                    }

                    if !foundExactPair {
                        let tAllIn = allTokensMatch(tPart, in: titleTokens, fieldCompact: titleBaseCompact)
                        let aAllIn = allTokensMatch(aPart, in: artistTokens, fieldCompact: artistBaseCompact)

                        if tExact && aAllIn {
                            if Weight.exactTitleAndPartialArtist > bestPartitionScore {
                                bestPartitionScore = Weight.exactTitleAndPartialArtist
                                bestPartitionTier = .exactTitleOrArtistWithPartnerMatch
                            }
                        } else if aExact && tAllIn {
                            if Weight.exactArtistAndTitleTokens > bestPartitionScore {
                                bestPartitionScore = Weight.exactArtistAndTitleTokens
                                bestPartitionTier = .exactTitleOrArtistWithPartnerMatch
                            }
                        } else if aExact && fuzzyMatchesField(tokens: tPart, fieldNorm: baseTitleNorm, fieldTokens: Array(titleTokens)) {
                            if Weight.fuzzyTitleWithExactArtist > bestPartitionScore {
                                bestPartitionScore = Weight.fuzzyTitleWithExactArtist
                                bestPartitionTier = .partialOrFuzzyMatch
                            }
                        } else if tExact && fuzzyMatchesField(tokens: aPart, fieldNorm: baseArtistNorm, fieldTokens: Array(artistTokens)) {
                            if Weight.fuzzyTitleWithExactArtist > bestPartitionScore {
                                bestPartitionScore = Weight.fuzzyTitleWithExactArtist
                                bestPartitionTier = .partialOrFuzzyMatch
                            }
                        }
                    }
                }
            }

            if bestPartitionScore > 0 {
                baseScore = bestPartitionScore
                tier = bestPartitionTier
                isExactTitleArtist = foundExactPair
            }
        }

        // 2. Single-side exact checks (title-only or artist-only queries, or multi-word exact title/artist)
        if baseScore == 0 {
            let fullTitleExact = isExactFieldMatch(
                tokens: queryTokens,
                baseNorm: baseTitleNorm,
                rawNorm: rawTitleNorm,
                baseCompact: titleBaseCompact,
                rawCompact: titleRawCompact
            )
            let fullArtistExact = isExactFieldMatch(
                tokens: queryTokens,
                baseNorm: baseArtistNorm,
                rawNorm: rawArtistNorm,
                baseCompact: artistBaseCompact,
                rawCompact: artistRawCompact
            )

            if fullTitleExact {
                baseScore = Weight.exactTitleOnly
                tier = .exactTitleOnly
            } else if fullArtistExact {
                baseScore = Weight.exactArtistOnly
                tier = .allTokensCovered
            }
        }

        // 3. All query tokens covered across title + artist (non-contiguous / mixed)
        if baseScore == 0 {
            let covered = queryTokens.allSatisfy { tok in
                combinedTokens.contains(tok) || (tok.count >= 4 && (titleBaseCompact.contains(tok) || artistBaseCompact.contains(tok)))
            }
            if covered {
                let hitsTitle = queryTokens.contains { titleTokens.contains($0) || (queryCompact.count >= 4 && titleBaseCompact.contains($0)) }
                let hitsArtist = queryTokens.contains { artistTokens.contains($0) || (queryCompact.count >= 4 && artistBaseCompact.contains($0)) }
                baseScore = (hitsTitle && hitsArtist) ? Weight.allTokensBothFields : Weight.allTokensSingleField
                tier = .allTokensCovered
            }
        }

        // 4. Partial / fuzzy token overlap
        if baseScore == 0 {
            var matchedWeight: Double = 0
            let titleTokenArr = Array(titleTokens)
            let artistTokenArr = Array(artistTokens)

            for tok in queryTokens {
                if combinedTokens.contains(tok) {
                    matchedWeight += 1.0
                } else if tok.count >= 4 && (titleBaseCompact.contains(tok) || artistBaseCompact.contains(tok)) {
                    matchedWeight += 0.85
                } else if hasFuzzyTokenMatch(tok, in: titleTokenArr) || hasFuzzyTokenMatch(tok, in: artistTokenArr) {
                    matchedWeight += 0.70
                }
            }

            if matchedWeight > 0 {
                let coverage = min(1.0, matchedWeight / Double(queryTokens.count))
                baseScore = Weight.partialBase + Int((coverage * Double(Weight.partialMaxSpan)).rounded())
                tier = .partialOrFuzzyMatch
            }
        }

        // 5. Within-tier modifiers (only applied when there is at least a partial match,
        //    so zero-match queries preserve pure upstream order).
        var finalScore = baseScore
        if baseScore > 0 {
            if matchedRequestedVariant {
                finalScore += Weight.requestedVersionBonus
            } else if unrequestedHeavy {
                finalScore += Weight.unrequestedHeavyVariantPenalty
            } else if unrequestedLight {
                finalScore += Weight.unrequestedLightVariantPenalty
            } else {
                finalScore += Weight.studioCleanBonus
            }

            if track.artistBrowseID != nil || track.albumBrowseID != nil {
                finalScore += Weight.officialArtistBonus
            }
            if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                (track.durationSeconds == 0 || (60...480).contains(track.durationSeconds)) {
                finalScore += Weight.albumAndDurationBonus
            }
        }

        let studioExact = isExactTitleArtist && (isCleanStudio || matchedRequestedVariant)
        return ScoredTrack(
            track: track,
            score: finalScore,
            tier: tier,
            isStudioExactTitleArtist: studioExact,
            upstreamIndex: upstreamIndex
        )
    }

    // MARK: - Field Matching Helpers

    private static func isExactFieldMatch(
        tokens: [String],
        baseNorm: String,
        rawNorm: String,
        baseCompact: String,
        rawCompact: String
    ) -> Bool {
        guard !tokens.isEmpty, !baseNorm.isEmpty else { return false }
        let partNorm = tokens.joined(separator: " ")
        if partNorm == baseNorm || partNorm == rawNorm {
            return true
        }
        let partCompact = tokens.joined()
        if partCompact.count >= 4 && (partCompact == baseCompact || partCompact == rawCompact) {
            return true
        }
        return false
    }

    private static func allTokensMatch(_ tokens: [String], in fieldTokens: Set<String>, fieldCompact: String) -> Bool {
        guard !tokens.isEmpty else { return false }
        if tokens.allSatisfy({ fieldTokens.contains($0) }) {
            return true
        }
        let joined = tokens.joined()
        return joined.count >= 4 && fieldCompact == joined
    }

    private static func fuzzyMatchesField(tokens: [String], fieldNorm: String, fieldTokens: [String]) -> Bool {
        guard !tokens.isEmpty, !fieldNorm.isEmpty else { return false }
        let partNorm = tokens.joined(separator: " ")
        let maxDist = partNorm.count >= 7 ? 2 : (partNorm.count >= 4 ? 1 : 0)
        if maxDist > 0 && levenshtein(partNorm, fieldNorm, maxLimit: maxDist) <= maxDist {
            return true
        }
        return tokens.allSatisfy { tok in
            fieldTokens.contains(tok) || hasFuzzyTokenMatch(tok, in: fieldTokens)
        }
    }

    private static func hasFuzzyTokenMatch(_ token: String, in candidates: [String]) -> Bool {
        let maxDist = token.count >= 7 ? 2 : (token.count >= 4 ? 1 : 0)
        guard maxDist > 0 else { return false }
        for cand in candidates {
            if abs(cand.count - token.count) > maxDist { continue }
            if levenshtein(token, cand, maxLimit: maxDist) <= maxDist {
                return true
            }
        }
        return false
    }

    /// Bounded Levenshtein distance (returns `maxLimit + 1` early if exceeded).
    private static func levenshtein(_ a: String, _ b: String, maxLimit: Int) -> Int {
        let s = Array(a.unicodeScalars)
        let t = Array(b.unicodeScalars)
        let m = s.count
        let n = t.count
        if abs(m - n) > maxLimit { return maxLimit + 1 }
        if m == 0 { return n }
        if n == 0 { return m }

        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            var rowMin = i
            for j in 1...n {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
                if curr[j] < rowMin { rowMin = curr[j] }
            }
            if rowMin > maxLimit { return maxLimit + 1 }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    // MARK: - Normalisation Helpers

    static func normalize(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")

        var out = ""
        out.reserveCapacity(folded.count)
        var prevSpace = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                prevSpace = false
            } else if scalar == "'" {
                // Drop apostrophes inside contractions/possessives ("don't" -> "dont", "rock'n'roll" -> "rocknroll")
                continue
            } else if !prevSpace {
                out.append(" ")
                prevSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func tokenize(_ normalized: String) -> [String] {
        normalized.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    static func compact(_ normalized: String) -> String {
        normalized.replacingOccurrences(of: " ", with: "")
    }

    static func stripFeaturing(from raw: String) -> String {
        var s = raw
        let patterns = [
            #"(?i)\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\s+[^\)\]]+[\)\]]"#,
            #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+.+$"#
        ]
        for pat in patterns {
            if let rx = try? NSRegularExpression(pattern: pat) {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            }
        }
        return normalize(s)
    }

    static func stripVersionAndFeaturing(from rawTitle: String) -> String {
        var s = rawTitle
        // Strip parenthetical / bracketed qualifiers like "(Live)", "[Milkman Remix]", "(Official Audio)", "(feat. ...)"
        let patterns = [
            #"(?i)\s*[\(\[][^\)\]]*(?:feat\.?|ft\.?|featuring|live|remix|mix|acoustic|unplugged|cover|karaoke|tribute|instrumental|remaster(?:ed)?|official|audio|video|lyric|version|edit|demo|slowed|sped\s*up|nightcore|reverb|session|stripped|deluxe|bonus|mono|stereo)[^\)\]]*[\)\]]"#,
            #"(?i)\s*[-–—]\s*(?:live|remix|acoustic|unplugged|cover|karaoke|tribute|instrumental|remaster(?:ed)?|radio\s*edit|slowed|sped\s*up|demo|from\s+the\s+vault).*$"#,
            #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+.+$"#
        ]
        for pat in patterns {
            if let rx = try? NSRegularExpression(pattern: pat) {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            }
        }
        let cleaned = normalize(s)
        return cleaned.isEmpty ? normalize(rawTitle) : cleaned
    }

    private static func matchedVariantKeywords(in normalizedText: String) -> Set<String> {
        guard !normalizedText.isEmpty else { return [] }
        let padded = " \(normalizedText) "
        var hits = Set<String>()
        for kw in heavyVariantKeywords + lightVariantKeywords {
            let normKw = normalize(kw)
            if !normKw.isEmpty && padded.contains(" \(normKw) ") {
                hits.insert(kw)
            }
        }
        return hits
    }
}
