import Foundation
import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published var savedTracks: [Track] = []
    @Published var favoriteIDs: Set<String> = []
    @Published var dislikedIDs: Set<String> = []
    @Published var playlists: [UserPlaylist] = []
    @Published var recentlyPlayed: [Track] = []
    @Published var recentSearches: [String] = []
    struct DownloadProgress: Equatable {
        let downloadedBytes: Int64
        let totalBytes: Int64

        var fraction: Double {
            guard totalBytes > 0 else { return 0 }
            return min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
        }

        var percentInt: Int {
            guard totalBytes > 0 else { return 0 }
            return min(100, max(0, Int((fraction * 100.0).rounded())))
        }

        var formattedMB: String {
            let dlMB = Double(downloadedBytes) / 1_048_576.0
            if totalBytes > 0 {
                let totMB = Double(totalBytes) / 1_048_576.0
                return String(format: "%.1f / %.1f MB", dlMB, totMB)
            }
            return String(format: "%.1f MB", dlMB)
        }
    }

    @Published var downloadedIDs: Set<String> = []
    @Published var downloadingIDs: Set<String> = []
    @Published var downloadProgress: [String: DownloadProgress] = [:]

    // Bulk playlist download progress
    @Published var bulkDownloadTotal: Int = 0
    @Published var bulkDownloadCompleted: Int = 0

    // User preferences
    @Published var filterAICovers: Bool = true { didSet { saveState() } }
    @Published var autoplayEnabled: Bool = true { didSet { saveState() } }
    @Published var oledBlackMode: Bool = false { didSet { saveState() } }
    @Published var showAudioVisualizer: Bool = true { didSet { saveState() } }
    // Normalised Live Visualizer defaults (single source of truth for
    // first launch, Reset, and the one-time migration below).
    // Each default is the exact CENTRE of its slider range: the values
    // that used to sit pinned at full-right (Smoothness 90%, Height 85%,
    // Bars 56) are now the midpoint, with equal room to go lower or
    // higher than before. Ranges: Sensitivity 0.10...1.90 (centre 1.00x),
    // Smoothness 0.53...1.27 (centre 90%), Height 0.55...1.15 (centre
    // 85%), Opacity 0.24...0.98 (centre 61%), Bars 38...74 (centre 56).
    static let defaultVisualizerSensitivity: Double = 1.00
    static let defaultVisualizerSmoothness: Double = 0.90
    static let defaultVisualizerHeightFraction: Double = 0.85
    static let defaultVisualizerOpacity: Double = 0.61
    static let defaultVisualizerBarCount: Int = 56

    @Published var visualizerSensitivity: Double = LibraryStore.defaultVisualizerSensitivity { didSet { saveState() } }
    @Published var visualizerSmoothness: Double = LibraryStore.defaultVisualizerSmoothness { didSet { saveState() } }
    @Published var visualizerHeightFraction: Double = LibraryStore.defaultVisualizerHeightFraction { didSet { saveState() } }
    @Published var visualizerOpacity: Double = LibraryStore.defaultVisualizerOpacity { didSet { saveState() } }
    @Published var visualizerBarCount: Int = LibraryStore.defaultVisualizerBarCount { didSet { saveState() } }
    @Published var dynamicIslandEnabled: Bool = true { didSet { saveState() } }
    @Published var scrubHapticsEnabled: Bool = true { didSet { saveState() } }
    @Published var sponsorBlockEnabled: Bool = true { didSet { saveState() } }
    @Published var preferMaxQuality: Bool = true { didSet { saveState() } }
    @Published var crossfadeSeconds: Double = 3.0 { didSet { saveState() } }
    @Published var eqPreset: EQPreset = .flat { didSet { persistActiveDeviceEQIfUserDriven() } }
    @Published var eqBandGains: [Float] = EQPreset.flat.gains { didSet { persistActiveDeviceEQIfUserDriven() } }
    @Published var bassBoostAmount: Double = 0.0 { didSet { persistActiveDeviceEQIfUserDriven() } }
    @Published var dolbyLimiterEnabled: Bool = false { didSet { saveState() } }
    @Published var activeAudioDeviceKey: String = AudioOutputDescriptor.builtInSpeakerKey
    @Published var activeAudioDeviceName: String = AudioOutputDescriptor.builtInDefault.displayName
    @Published var activeAudioDeviceIcon: String = AudioOutputDescriptor.builtInDefault.iconName
    private(set) var deviceEQProfiles: [String: DeviceEQProfile] = [:]
    private var isApplyingDeviceProfile: Bool = false
    @Published var slowedEnabled: Bool = false { didSet { saveState() } }
    @Published var playbackSpeed: Double = 0.85 { didSet { saveState() } }
    @Published var reverbEnabled: Bool = false { didSet { saveState() } }
    @Published var reverbAmount: Double = 32.0 { didSet { saveState() } }
    @Published var allowYouTubeVideosAsAudio: Bool = true { didSet { saveState() } }

    private struct PersistedState: Codable {
        var savedTracks: [Track]
        var favoriteIDs: [String]
        var playlists: [UserPlaylist]
        var recentlyPlayed: [Track]
        var recentSearches: [String]
        var filterAICovers: Bool
        var autoplayEnabled: Bool
        var oledBlackMode: Bool?
        var showAudioVisualizer: Bool?
        var dynamicIslandEnabled: Bool?
        var scrubHapticsEnabled: Bool?
        var sponsorBlockEnabled: Bool?
        var preferMaxQuality: Bool?
        var crossfadeSeconds: Double?
        var eqPreset: EQPreset?
        var eqBandGains: [Float]?
        var bassBoostAmount: Double?
        var slowedReverbEnabled: Bool?
        var dolbyLimiterEnabled: Bool?
        var dolbyLimiterDefaultOffMigrated: Bool?
        var slowedEnabled: Bool?
        var playbackSpeed: Double?
        var reverbEnabled: Bool?
        var reverbAmount: Double?
        var allowYouTubeVideosAsAudio: Bool?
        var dislikedIDs: [String]?
        var visualizerSensitivity: Double?
        var visualizerSmoothness: Double?
        var visualizerHeightFraction: Double?
        var visualizerOpacity: Double?
        var visualizerBarCount: Int?
        var visualizerDefaultsVersion: Int?
        var deviceEQProfiles: [String: DeviceEQProfile]?
    }

    private var stateURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sonora_library.json")
    }

    private var offlineDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfflineCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        loadState()
        refreshDownloadedIDs()
    }

    func localAudioURL(for trackID: String) -> URL {
        offlineDir.appendingPathComponent("\(trackID).m4a")
    }

    func isDownloaded(_ trackID: String) -> Bool {
        downloadedIDs.contains(trackID)
    }

    func isFavorite(_ trackID: String) -> Bool {
        favoriteIDs.contains(trackID)
    }

    func isDisliked(_ trackID: String) -> Bool {
        dislikedIDs.contains(trackID)
    }

    func toggleDislike(_ track: Track) {
        let newRating: YouTubeMusicService.TrackRating
        if dislikedIDs.contains(track.id) {
            dislikedIDs.remove(track.id)
            newRating = .indifferent
        } else {
            dislikedIDs.insert(track.id)
            favoriteIDs.remove(track.id)
            newRating = .dislike
        }
        saveState()

        // Two-Way YT Music Dislike Sync
        if YouTubeAuthManager.shared.isSignedIn {
            Task {
                _ = await YouTubeMusicService.shared.rateTrack(videoID: track.id, rating: newRating)
            }
        }
    }

    func applyRemoteRating(_ track: Track, rating: YouTubeMusicService.TrackRating) {
        switch rating {
        case .like:
            favoriteIDs.insert(track.id)
            dislikedIDs.remove(track.id)
            if !savedTracks.contains(where: { $0.id == track.id }) {
                savedTracks.insert(track, at: 0)
            }
        case .dislike:
            dislikedIDs.insert(track.id)
            favoriteIDs.remove(track.id)
        case .indifferent:
            favoriteIDs.remove(track.id)
            dislikedIDs.remove(track.id)
        }
        saveState()
    }

    func syncYTLikedSongsIfSignedIn() {
        guard YouTubeAuthManager.shared.isSignedIn else { return }
        Task {
            let liked = await YouTubeMusicService.shared.fetchLikedMusic()
            if !liked.isEmpty {
                await MainActor.run {
                    self.mergeYTLikedSongs(liked)
                }
            }
        }
    }

    func resetVisualizerDefaults() {
        visualizerSensitivity = Self.defaultVisualizerSensitivity
        visualizerSmoothness = Self.defaultVisualizerSmoothness
        visualizerHeightFraction = Self.defaultVisualizerHeightFraction
        visualizerOpacity = Self.defaultVisualizerOpacity
        visualizerBarCount = Self.defaultVisualizerBarCount
    }

    private func persistActiveDeviceEQIfUserDriven() {
        guard !isApplyingDeviceProfile else { return }
        let profile = DeviceEQProfile(
            preset: eqPreset,
            bandGains: eqBandGains.count == 10 ? eqBandGains : eqPreset.gains,
            bassBoostAmount: bassBoostAmount,
            deviceName: activeAudioDeviceName
        ).normalized
        deviceEQProfiles[activeAudioDeviceKey] = profile
        saveState()
    }

    @discardableResult
    func switchActiveAudioDevice(_ descriptor: AudioOutputDescriptor) -> Bool {
        let changed = activeAudioDeviceKey != descriptor.key
            || activeAudioDeviceName != descriptor.displayName
            || activeAudioDeviceIcon != descriptor.iconName

        isApplyingDeviceProfile = true
        defer { isApplyingDeviceProfile = false }

        activeAudioDeviceKey = descriptor.key
        activeAudioDeviceName = descriptor.displayName
        activeAudioDeviceIcon = descriptor.iconName

        let target = (deviceEQProfiles[descriptor.key] ?? .flat).normalized
        eqPreset = target.preset
        eqBandGains = target.bandGains
        bassBoostAmount = target.bassBoostAmount
        return changed
    }

    func resetCurrentDeviceEQProfile() {
        isApplyingDeviceProfile = true
        eqPreset = .flat
        eqBandGains = EQPreset.flat.gains
        bassBoostAmount = 0.0
        isApplyingDeviceProfile = false
        deviceEQProfiles.removeValue(forKey: activeAudioDeviceKey)
        saveState()
    }

    func isSaved(_ trackID: String) -> Bool {
        savedTracks.contains { $0.id == trackID }
    }

    func toggleFavorite(_ track: Track) {
        let newRating: YouTubeMusicService.TrackRating
        if favoriteIDs.contains(track.id) {
            favoriteIDs.remove(track.id)
            newRating = .indifferent
        } else {
            favoriteIDs.insert(track.id)
            dislikedIDs.remove(track.id)
            saveTrackToLibrary(track)
            newRating = .like
        }
        saveState()

        // Two-Way YT Music Like Sync
        if YouTubeAuthManager.shared.isSignedIn {
            Task {
                _ = await YouTubeMusicService.shared.rateTrack(videoID: track.id, rating: newRating)
            }
        }
    }

    func mergeYTLikedSongs(_ ytTracks: [Track]) {
        for t in ytTracks {
            favoriteIDs.insert(t.id)
            if !savedTracks.contains(where: { $0.id == t.id }) {
                savedTracks.append(t)
            }
        }
        saveState()
    }

    func saveTrackToLibrary(_ track: Track) {
        if !savedTracks.contains(where: { $0.id == track.id }) {
            savedTracks.insert(track, at: 0)
            saveState()
        }
    }

    func removeTrackFromLibrary(_ trackID: String) {
        savedTracks.removeAll { $0.id == trackID }
        favoriteIDs.remove(trackID)
        for idx in playlists.indices {
            playlists[idx].trackIDs.removeAll { $0 == trackID }
        }
        saveState()
    }

    func recordPlayed(_ track: Track) {
        recentlyPlayed.removeAll { $0.id == track.id }
        recentlyPlayed.insert(track, at: 0)
        if recentlyPlayed.count > 40 {
            recentlyPlayed = Array(recentlyPlayed.prefix(40))
        }
        saveState()
    }

    func recordSearch(_ query: String) {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        recentSearches.insert(clean, at: 0)
        if recentSearches.count > 12 {
            recentSearches = Array(recentSearches.prefix(12))
        }
        saveState()
    }

    func createPlaylist(name: String, initialTrack: Track? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var ids: [String] = []
        if let t = initialTrack {
            saveTrackToLibrary(t)
            ids.append(t.id)
        }
        playlists.insert(UserPlaylist(name: trimmed, trackIDs: ids), at: 0)
        saveState()
    }

    func addTrack(_ track: Track, to playlistID: UUID) {
        saveTrackToLibrary(track)
        if let idx = playlists.firstIndex(where: { $0.id == playlistID }) {
            if !playlists[idx].trackIDs.contains(track.id) {
                playlists[idx].trackIDs.append(track.id)
                saveState()
            }
        }
    }

    func deletePlaylist(_ playlistID: UUID) {
        playlists.removeAll { $0.id == playlistID }
        saveState()
    }

    func tracks(for playlist: UserPlaylist) -> [Track] {
        let map = Dictionary((savedTracks + recentlyPlayed).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return playlist.trackIDs.compactMap { map[$0] }
    }

    var favoriteTracks: [Track] {
        let all = savedTracks + recentlyPlayed
        var seen = Set<String>()
        return all.filter { t in
            guard favoriteIDs.contains(t.id), !seen.contains(t.id) else { return false }
            seen.insert(t.id)
            return true
        }
    }

    var downloadedTracks: [Track] {
        let all = savedTracks + recentlyPlayed
        var seen = Set<String>()
        return all.filter { t in
            guard downloadedIDs.contains(t.id), !seen.contains(t.id) else { return false }
            seen.insert(t.id)
            return true
        }
    }

    func downloadTrack(_ track: Track) {
        guard !downloadedIDs.contains(track.id), !downloadingIDs.contains(track.id) else { return }
        downloadingIDs.insert(track.id)
        downloadProgress[track.id] = DownloadProgress(downloadedBytes: 0, totalBytes: 0)
        saveTrackToLibrary(track)

        Task {
            defer {
                Task { @MainActor in
                    self.downloadingIDs.remove(track.id)
                    self.downloadProgress.removeValue(forKey: track.id)
                }
            }
            let maxQ = preferMaxQuality
            let dest = localAudioURL(for: track.id)
            var ok = false

            let reportProgress: @Sendable (Int64, Int64) -> Void = { [weak self] dl, total in
                Task { @MainActor [weak self] in
                    self?.downloadProgress[track.id] = DownloadProgress(downloadedBytes: dl, totalBytes: total)
                }
            }

            if maxQ, let saavn = await JioSaavnService.shared.resolve320Stream(
                title: track.title,
                artist: track.artist,
                expectedDuration: track.durationSeconds
            ), !saavn.isHLS {
                ok = await YouTubeMusicService.shared.downloadToDestination(stream: saavn, dest: dest, onProgress: reportProgress)
            }

            // Automatic fallback to YouTube Music stream if JioSaavn unavailable or download failed
            if !ok, let yt = await YouTubeMusicService.shared.resolveAudioStream(videoID: track.id, preferMaxQuality: maxQ), !yt.isHLS {
                ok = await YouTubeMusicService.shared.downloadToDestination(stream: yt, dest: dest, onProgress: reportProgress)
            }

            if ok {
                await MainActor.run {
                    self.downloadedIDs.insert(track.id)
                }
            }
        }
    }

    func downloadAll(_ tracks: [Track]) {
        let pending = tracks.filter { !downloadedIDs.contains($0.id) && !downloadingIDs.contains($0.id) }
        guard !pending.isEmpty else { return }
        bulkDownloadTotal = pending.count
        bulkDownloadCompleted = 0
        for t in pending {
            downloadingIDs.insert(t.id)
            downloadProgress[t.id] = DownloadProgress(downloadedBytes: 0, totalBytes: 0)
            saveTrackToLibrary(t)
        }

        let maxQ = preferMaxQuality
        Task {
            for track in pending {
                let dest = localAudioURL(for: track.id)
                var ok = false
                let reportProgress: @Sendable (Int64, Int64) -> Void = { [weak self] dl, total in
                    Task { @MainActor [weak self] in
                        self?.downloadProgress[track.id] = DownloadProgress(downloadedBytes: dl, totalBytes: total)
                    }
                }

                if maxQ, let saavn = await JioSaavnService.shared.resolve320Stream(
                    title: track.title,
                    artist: track.artist,
                    expectedDuration: track.durationSeconds
                ), !saavn.isHLS {
                    ok = await YouTubeMusicService.shared.downloadToDestination(stream: saavn, dest: dest, onProgress: reportProgress)
                }
                if !ok, let yt = await YouTubeMusicService.shared.resolveAudioStream(videoID: track.id, preferMaxQuality: maxQ), !yt.isHLS {
                    ok = await YouTubeMusicService.shared.downloadToDestination(stream: yt, dest: dest, onProgress: reportProgress)
                }

                await MainActor.run {
                    self.downloadingIDs.remove(track.id)
                    self.downloadProgress.removeValue(forKey: track.id)
                    if ok { self.downloadedIDs.insert(track.id) }
                    self.bulkDownloadCompleted += 1
                }
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run {
                self.bulkDownloadTotal = 0
                self.bulkDownloadCompleted = 0
            }
        }
    }

    func removeDownload(_ trackID: String) {
        try? FileManager.default.removeItem(at: localAudioURL(for: trackID))
        downloadedIDs.remove(trackID)
    }

    func clearAllDownloads() {
        for id in downloadedIDs {
            try? FileManager.default.removeItem(at: localAudioURL(for: id))
        }
        downloadedIDs.removeAll()
    }

    func fileSizeBytes(for trackID: String) -> Int64? {
        let url = localAudioURL(for: trackID)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return nil
        }
        return size.int64Value
    }

    func formattedFileSize(for trackID: String) -> String? {
        guard let bytes = fileSizeBytes(for: trackID), bytes > 0 else { return nil }
        return Self.formatBytes(bytes)
    }

    var totalDownloadsBytes: Int64 {
        var total: Int64 = 0
        for id in downloadedIDs {
            if let b = fileSizeBytes(for: id) {
                total += b
            }
        }
        return total
    }

    var formattedTotalDownloadsSize: String {
        Self.formatBytes(totalDownloadsBytes)
    }

    var deviceAvailableStorageBytes: Int64 {
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        if let vals = try? homeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let important = vals.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let avail = vals.volumeAvailableCapacity, avail > 0 {
                return Int64(avail)
            }
        }
        return 0
    }

    var deviceTotalStorageBytes: Int64 {
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        if let vals = try? homeURL.resourceValues(forKeys: [.volumeTotalCapacityKey]),
           let total = vals.volumeTotalCapacity, total > 0 {
            return Int64(total)
        }
        return 0
    }

    var formattedAvailableStorage: String {
        Self.formatBytes(deviceAvailableStorageBytes)
    }

    /// Average downloaded track size (falls back to ~8.5 MB for a 3.5-min 320 kbps AAC track)
    var averageSongBytes: Int64 {
        let count = Int64(downloadedIDs.count)
        if count > 0 && totalDownloadsBytes > 0 {
            return max(1_000_000, totalDownloadsBytes / count)
        }
        return 8_500_000
    }

    var estimatedAdditionalSongsCount: Int {
        let free = deviceAvailableStorageBytes
        guard free > 0 else { return 0 }
        return Int(free / averageSongBytes)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = bytes >= 1_000_000_000 ? [.useGB] : [.useMB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func refreshDownloadedIDs() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: offlineDir.path)) ?? []
        downloadedIDs = Set(files.filter { $0.hasSuffix(".m4a") }.map { $0.replacingOccurrences(of: ".m4a", with: "") })
    }

    private var saveTask: Task<Void, Never>?

    private func saveState() {
        let state = PersistedState(
            savedTracks: savedTracks,
            favoriteIDs: Array(favoriteIDs),
            playlists: playlists,
            recentlyPlayed: recentlyPlayed,
            recentSearches: recentSearches,
            filterAICovers: filterAICovers,
            autoplayEnabled: autoplayEnabled,
            oledBlackMode: oledBlackMode,
            showAudioVisualizer: showAudioVisualizer,
            dynamicIslandEnabled: dynamicIslandEnabled,
            scrubHapticsEnabled: scrubHapticsEnabled,
            sponsorBlockEnabled: sponsorBlockEnabled,
            preferMaxQuality: preferMaxQuality,
            crossfadeSeconds: crossfadeSeconds,
            eqPreset: eqPreset,
            eqBandGains: eqBandGains,
            bassBoostAmount: bassBoostAmount,
            slowedReverbEnabled: slowedEnabled || reverbEnabled,
            dolbyLimiterEnabled: dolbyLimiterEnabled,
            dolbyLimiterDefaultOffMigrated: true,
            slowedEnabled: slowedEnabled,
            playbackSpeed: playbackSpeed,
            reverbEnabled: reverbEnabled,
            reverbAmount: reverbAmount,
            allowYouTubeVideosAsAudio: allowYouTubeVideosAsAudio,
            dislikedIDs: Array(dislikedIDs),
            visualizerSensitivity: visualizerSensitivity,
            visualizerSmoothness: visualizerSmoothness,
            visualizerHeightFraction: visualizerHeightFraction,
            visualizerOpacity: visualizerOpacity,
            visualizerBarCount: visualizerBarCount,
            visualizerDefaultsVersion: 2,
            deviceEQProfiles: deviceEQProfiles
        )
        let targetURL = stateURL
        saveTask?.cancel()
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: targetURL, options: .atomic)
            }
        }
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return
        }
        savedTracks = state.savedTracks
        favoriteIDs = Set(state.favoriteIDs)
        playlists = state.playlists
        recentlyPlayed = state.recentlyPlayed
        recentSearches = state.recentSearches
        filterAICovers = state.filterAICovers
        autoplayEnabled = state.autoplayEnabled
        oledBlackMode = state.oledBlackMode ?? false
        showAudioVisualizer = state.showAudioVisualizer ?? true
        dynamicIslandEnabled = state.dynamicIslandEnabled ?? true
        scrubHapticsEnabled = state.scrubHapticsEnabled ?? true
        sponsorBlockEnabled = state.sponsorBlockEnabled ?? true
        preferMaxQuality = state.preferMaxQuality ?? true
        crossfadeSeconds = state.crossfadeSeconds ?? 3.0
        isApplyingDeviceProfile = true
        defer { isApplyingDeviceProfile = false }

        if let savedProfiles = state.deviceEQProfiles {
            var sanitized: [String: DeviceEQProfile] = [:]
            for (key, profile) in savedProfiles where !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sanitized[key] = profile.normalized
            }
            deviceEQProfiles = sanitized
        } else {
            // One-time migration: preserve existing global EQ under iPhone Speaker profile
            let legacyPreset = state.eqPreset ?? .flat
            let legacyGains = (state.eqBandGains?.count == 10) ? (state.eqBandGains ?? legacyPreset.gains) : legacyPreset.gains
            let legacyBass = state.bassBoostAmount ?? 0.0
            let hasLegacyEQ = legacyPreset != .flat
                || legacyGains.contains { abs($0) > 0.1 }
                || legacyBass > 0.1
            if hasLegacyEQ {
                deviceEQProfiles[AudioOutputDescriptor.builtInSpeakerKey] = DeviceEQProfile(
                    preset: legacyPreset,
                    bandGains: legacyGains,
                    bassBoostAmount: legacyBass,
                    deviceName: AudioOutputDescriptor.builtInDefault.displayName
                ).normalized
            }
        }

        let initialProfile = (deviceEQProfiles[activeAudioDeviceKey] ?? .flat).normalized
        eqPreset = initialProfile.preset
        eqBandGains = initialProfile.bandGains
        bassBoostAmount = initialProfile.bassBoostAmount
        if state.dolbyLimiterDefaultOffMigrated == true {
            dolbyLimiterEnabled = state.dolbyLimiterEnabled ?? false
        } else {
            // One-time v3.2.4 migration: previous release forced dolbyLimiterEnabled: true on disk;
            // reset existing installs to default OFF once, then respect future user choices.
            dolbyLimiterEnabled = false
            saveState()
        }
        slowedEnabled = state.slowedEnabled ?? (state.slowedReverbEnabled ?? false)
        playbackSpeed = state.playbackSpeed ?? 0.85
        reverbEnabled = state.reverbEnabled ?? (state.slowedReverbEnabled ?? false)
        reverbAmount = state.reverbAmount ?? 32.0
        allowYouTubeVideosAsAudio = state.allowYouTubeVideosAsAudio ?? true
        dislikedIDs = Set(state.dislikedIDs ?? [])
        if (state.visualizerDefaultsVersion ?? 0) < 2 {
            // One-time migration (v3.1.1): sliders were re-centred on the
            // preferred values, so every control starts exactly at its
            // centre default (the old full-right look, now mid-slider).
            resetVisualizerDefaults()
            saveState()
        } else {
            // Clamp stored values into the re-centred ranges/steps.
            visualizerSensitivity = min(1.90, max(0.10, ((state.visualizerSensitivity ?? Self.defaultVisualizerSensitivity) / 0.05).rounded() * 0.05))
            visualizerSmoothness = min(1.27, max(0.53, ((state.visualizerSmoothness ?? Self.defaultVisualizerSmoothness) * 100).rounded() / 100))
            visualizerHeightFraction = min(1.15, max(0.55, ((state.visualizerHeightFraction ?? Self.defaultVisualizerHeightFraction) * 100).rounded() / 100))
            visualizerOpacity = min(0.98, max(0.24, ((state.visualizerOpacity ?? Self.defaultVisualizerOpacity) * 100).rounded() / 100))
            let storedBars = state.visualizerBarCount ?? Self.defaultVisualizerBarCount
            visualizerBarCount = min(74, max(38, (storedBars / 2) * 2))
        }
    }
}
