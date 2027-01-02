import Foundation
import SwiftUI
import os

/// Per-track observable progress token so a download tick ONLY invalidates
/// the affected track's row/pill leaf views — never LibraryStore, Home, Library, Search, or NowPlayingView.
@MainActor
final class TrackDownloadProgress: ObservableObject {
    @Published private(set) var progress: LibraryStore.DownloadProgress

    init(initial: LibraryStore.DownloadProgress = .init(downloadedBytes: 0, totalBytes: 0)) {
        self.progress = initial
    }

    func update(_ next: LibraryStore.DownloadProgress) {
        guard progress != next else { return }
        progress = next
    }
}

/// Thread-safe gate + pending snapshot buffer for coalesced UI publishing.
/// Pauses MainActor progress dispatches while app is backgrounded or during swipe-down drag,
/// while letting the underlying URLSession downloads run uninterrupted at full speed.
final class DownloadUIPublishGate: Sendable {
    private struct State: Sendable {
        var isAppActive: Bool = true
        var isInteractionPaused: Bool = false
        var pending: [String: LibraryStore.DownloadProgress] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var shouldDispatchUI: Bool {
        lock.withLock { $0.isAppActive && !$0.isInteractionPaused }
    }

    func recordOrCheckDispatch(trackID: String, progress: LibraryStore.DownloadProgress) -> Bool {
        lock.withLock { state in
            if state.isAppActive && !state.isInteractionPaused {
                state.pending.removeValue(forKey: trackID)
                return true
            }
            state.pending[trackID] = progress
            return false
        }
    }

    func clearPending(for trackID: String) {
        lock.withLock { _ = $0.pending.removeValue(forKey: trackID) }
    }

    func setAppActive(_ active: Bool) -> [String: LibraryStore.DownloadProgress] {
        lock.withLock { state in
            state.isAppActive = active
            guard state.isAppActive && !state.isInteractionPaused else { return [:] }
            let flushed = state.pending
            state.pending.removeAll(keepingCapacity: true)
            return flushed
        }
    }

    func setInteractionPaused(_ paused: Bool) -> [String: LibraryStore.DownloadProgress] {
        lock.withLock { state in
            state.isInteractionPaused = paused
            guard state.isAppActive && !state.isInteractionPaused else { return [:] }
            let flushed = state.pending
            state.pending.removeAll(keepingCapacity: true)
            return flushed
        }
    }
}

/// Per-download thread-safe coalescer: caps UI publishing to <= 8.3 Hz (120ms) and only
/// emits when displayed percentage, 0.1 MB label, or total-size discovery actually changes.
final class DownloadProgressCoalescer: Sendable {
    private struct State: Sendable {
        var lastEmitTime: CFAbsoluteTime = 0
        var lastPercent: Int = -1
        var lastTenthMB: Int64 = -1
        var lastTotal: Int64 = 0
        var lastBytes: Int64 = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let minInterval: CFAbsoluteTime = 0.12 // <= 8.3 Hz

    func reset() {
        lock.withLock { state in
            state = State()
        }
    }

    func filter(downloadedBytes rawDL: Int64, totalBytes rawTotal: Int64) -> LibraryStore.DownloadProgress? {
        let now = CFAbsoluteTimeGetCurrent()
        return lock.withLock { state in
            let dl = max(state.lastBytes, rawDL)
            let total = max(state.lastTotal, rawTotal)
            let prog = LibraryStore.DownloadProgress(downloadedBytes: dl, totalBytes: total)
            let pct = prog.percentInt
            let tenthMB = dl / 104_858 // 0.1 MB step

            let totalDiscovered = (state.lastTotal == 0 && total > 0)
            let reachedEnd = (total > 0 && dl >= total && state.lastBytes < total)
            let displayChanged = (pct != state.lastPercent) || (tenthMB != state.lastTenthMB) || totalDiscovered

            guard displayChanged || reachedEnd else { return nil }
            if !totalDiscovered && !reachedEnd && (now - state.lastEmitTime) < minInterval {
                return nil
            }

            state.lastEmitTime = now
            state.lastPercent = pct
            state.lastTenthMB = tenthMB
            state.lastTotal = total
            state.lastBytes = dl
            return prog
        }
    }
}

/// Isolated download progress store: holds per-track progress observables and the single
/// Library-row summary progress so high-frequency progress updates never invalidate LibraryStore.
@MainActor
final class DownloadProgressStore: ObservableObject {
    @Published private(set) var summaryProgress: LibraryStore.DownloadProgress?

    let uiGate = DownloadUIPublishGate()
    private var trackers: [String: TrackDownloadProgress] = [:]
    private var activeOrder: [String] = []

    func tracker(for trackID: String) -> TrackDownloadProgress {
        if let existing = trackers[trackID] {
            return existing
        }
        let created = TrackDownloadProgress()
        trackers[trackID] = created
        return created
    }

    func begin(trackID: String) {
        let initial = LibraryStore.DownloadProgress(downloadedBytes: 0, totalBytes: 0)
        tracker(for: trackID).update(initial)
        if !activeOrder.contains(trackID) {
            activeOrder.append(trackID)
        }
        if activeOrder.first == trackID {
            summaryProgress = initial
        }
    }

    func apply(trackID: String, progress: LibraryStore.DownloadProgress) {
        guard activeOrder.contains(trackID) else { return }
        tracker(for: trackID).update(progress)
        if activeOrder.first == trackID {
            if summaryProgress != progress {
                summaryProgress = progress
            }
        }
    }

    func finish(trackID: String) {
        uiGate.clearPending(for: trackID)
        activeOrder.removeAll { $0 == trackID }
        trackers.removeValue(forKey: trackID)
        if let nextFirst = activeOrder.first, let nextProg = trackers[nextFirst]?.progress {
            summaryProgress = nextProg
        } else {
            summaryProgress = nil
        }
    }

    func setAppActive(_ active: Bool) {
        let flushed = uiGate.setAppActive(active)
        for (id, prog) in flushed {
            apply(trackID: id, progress: prog)
        }
    }

    func setInteractionPaused(_ paused: Bool) {
        let flushed = uiGate.setInteractionPaused(paused)
        for (id, prog) in flushed {
            apply(trackID: id, progress: prog)
        }
    }

    nonisolated func makeReporter(for trackID: String, coalescer: DownloadProgressCoalescer) -> @Sendable (Int64, Int64) -> Void {
        let gate = self.uiGate
        return { [weak self] dl, total in
            guard let filtered = coalescer.filter(downloadedBytes: dl, totalBytes: total) else { return }
            guard gate.recordOrCheckDispatch(trackID: trackID, progress: filtered) else { return }
            Task { @MainActor [weak self] in
                self?.apply(trackID: trackID, progress: filtered)
            }
        }
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var savedTracks: [Track] = []
    @Published var favoriteIDs: Set<String> = []
    @Published var dislikedIDs: Set<String> = []
    @Published var playlists: [UserPlaylist] = []
    @Published var recentlyPlayed: [Track] = []
    @Published var recentSearches: [String] = []
    struct DownloadProgress: Equatable, Sendable {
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

    /// Isolated high-frequency download progress store (NOT @Published on LibraryStore).
    let downloadProgressStore = DownloadProgressStore()

    /// In-memory file-size cache keyed by trackID (avoids synchronous FileManager stat() in SwiftUI row bodies).
    private var downloadedFileSizes: [String: Int64] = [:]
    @Published private(set) var cachedAvailableStorageBytes: Int64 = 0
    @Published private(set) var cachedTotalStorageBytes: Int64 = 0
    private var lastStorageRefreshTime: CFAbsoluteTime = 0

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

    private let stateURL: URL
    private let offlineDir: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        self.stateURL = appSupport.appendingPathComponent("sonora_library.json")

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfflineCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        self.offlineDir = docs

        loadState()
        refreshDownloadedIDs()
        refreshStorageStatsIfNeeded(force: true)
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
        downloadProgressStore.begin(trackID: track.id)
        saveTrackToLibrary(track)

        let maxQ = preferMaxQuality
        let dest = localAudioURL(for: track.id)
        let progressStore = downloadProgressStore

        Task.detached(priority: .utility) { [weak self] in
            let coalescer = DownloadProgressCoalescer()
            let reportProgress = progressStore.makeReporter(for: track.id, coalescer: coalescer)
            var result: (ok: Bool, size: Int64) = (false, 0)

            if maxQ, let saavn = await JioSaavnService.shared.resolve320Stream(
                title: track.title,
                artist: track.artist,
                expectedDuration: track.durationSeconds
            ), !saavn.isHLS {
                result = await YouTubeMusicService.shared.downloadToDestinationWithSize(
                    stream: saavn,
                    dest: dest,
                    onProgress: reportProgress
                )
            }

            // Automatic fallback to YouTube Music stream if JioSaavn unavailable or download failed
            if !result.ok {
                coalescer.reset()
                if let yt = await YouTubeMusicService.shared.resolveAudioStream(videoID: track.id, preferMaxQuality: maxQ), !yt.isHLS {
                    result = await YouTubeMusicService.shared.downloadToDestinationWithSize(
                        stream: yt,
                        dest: dest,
                        onProgress: reportProgress
                    )
                }
            }

            let finalOK = result.ok
            let finalSize = result.size
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.downloadingIDs.remove(track.id)
                self.downloadProgressStore.finish(trackID: track.id)
                if finalOK {
                    if finalSize > 0 {
                        self.downloadedFileSizes[track.id] = finalSize
                    }
                    self.downloadedIDs.insert(track.id)
                    self.refreshStorageStatsIfNeeded(force: true)
                }
            }
        }
    }

    func downloadAll(_ tracks: [Track]) {
        let pending = tracks.filter { !downloadedIDs.contains($0.id) && !downloadingIDs.contains($0.id) }
        guard !pending.isEmpty else { return }
        bulkDownloadTotal = pending.count
        bulkDownloadCompleted = 0

        var addedAnyTrack = false
        for t in pending {
            downloadingIDs.insert(t.id)
            downloadProgressStore.begin(trackID: t.id)
            if !savedTracks.contains(where: { $0.id == t.id }) {
                savedTracks.insert(t, at: 0)
                addedAnyTrack = true
            }
        }
        if addedAnyTrack {
            saveState()
        }

        let maxQ = preferMaxQuality
        let offlineRoot = offlineDir
        let progressStore = downloadProgressStore

        Task.detached(priority: .utility) { [weak self] in
            for track in pending {
                let dest = offlineRoot.appendingPathComponent("\(track.id).m4a")
                let coalescer = DownloadProgressCoalescer()
                let reportProgress = progressStore.makeReporter(for: track.id, coalescer: coalescer)
                var result: (ok: Bool, size: Int64) = (false, 0)

                if maxQ, let saavn = await JioSaavnService.shared.resolve320Stream(
                    title: track.title,
                    artist: track.artist,
                    expectedDuration: track.durationSeconds
                ), !saavn.isHLS {
                    result = await YouTubeMusicService.shared.downloadToDestinationWithSize(
                        stream: saavn,
                        dest: dest,
                        onProgress: reportProgress
                    )
                }
                if !result.ok {
                    coalescer.reset()
                    if let yt = await YouTubeMusicService.shared.resolveAudioStream(videoID: track.id, preferMaxQuality: maxQ), !yt.isHLS {
                        result = await YouTubeMusicService.shared.downloadToDestinationWithSize(
                            stream: yt,
                            dest: dest,
                            onProgress: reportProgress
                        )
                    }
                }

                let finalOK = result.ok
                let finalSize = result.size
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.downloadingIDs.remove(track.id)
                    self.downloadProgressStore.finish(trackID: track.id)
                    if finalOK {
                        if finalSize > 0 {
                            self.downloadedFileSizes[track.id] = finalSize
                        }
                        self.downloadedIDs.insert(track.id)
                    }
                    self.bulkDownloadCompleted += 1
                }
            }
            await MainActor.run { [weak self] in
                self?.refreshStorageStatsIfNeeded(force: true)
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run { [weak self] in
                self?.bulkDownloadTotal = 0
                self?.bulkDownloadCompleted = 0
            }
        }
    }

    func removeDownload(_ trackID: String) {
        let targetURL = localAudioURL(for: trackID)
        downloadedIDs.remove(trackID)
        downloadedFileSizes.removeValue(forKey: trackID)
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: targetURL)
        }
        refreshStorageStatsIfNeeded(force: true)
    }

    func clearAllDownloads() {
        let urls = downloadedIDs.map { localAudioURL(for: $0) }
        downloadedIDs.removeAll()
        downloadedFileSizes.removeAll()
        Task.detached(priority: .utility) {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
        refreshStorageStatsIfNeeded(force: true)
    }

    func fileSizeBytes(for trackID: String) -> Int64? {
        guard downloadedIDs.contains(trackID) else { return nil }
        return downloadedFileSizes[trackID]
    }

    func formattedFileSize(for trackID: String) -> String? {
        guard let bytes = fileSizeBytes(for: trackID), bytes > 0 else { return nil }
        return Self.formatBytes(bytes)
    }

    var totalDownloadsBytes: Int64 {
        var total: Int64 = 0
        for id in downloadedIDs {
            if let b = downloadedFileSizes[id] {
                total += b
            }
        }
        return total
    }

    var formattedTotalDownloadsSize: String {
        Self.formatBytes(totalDownloadsBytes)
    }

    var deviceAvailableStorageBytes: Int64 {
        cachedAvailableStorageBytes
    }

    var deviceTotalStorageBytes: Int64 {
        cachedTotalStorageBytes
    }

    var formattedAvailableStorage: String {
        Self.formatBytes(cachedAvailableStorageBytes)
    }

    func refreshStorageStatsIfNeeded(force: Bool = false) {
        let now = CFAbsoluteTimeGetCurrent()
        if !force && (now - lastStorageRefreshTime) < 15.0 && cachedTotalStorageBytes > 0 {
            return
        }
        lastStorageRefreshTime = now
        Task.detached(priority: .utility) { [weak self] in
            let homeURL = URL(fileURLWithPath: NSHomeDirectory())
            var avail: Int64 = 0
            var total: Int64 = 0
            if let vals = try? homeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]) {
                if let important = vals.volumeAvailableCapacityForImportantUsage, important > 0 {
                    avail = important
                } else if let a = vals.volumeAvailableCapacity, a > 0 {
                    avail = Int64(a)
                }
                if let t = vals.volumeTotalCapacity, t > 0 {
                    total = Int64(t)
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.cachedAvailableStorageBytes != avail {
                    self.cachedAvailableStorageBytes = avail
                }
                if self.cachedTotalStorageBytes != total {
                    self.cachedTotalStorageBytes = total
                }
            }
        }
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

    private static let mbFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useMB, .useKB]
        f.countStyle = .file
        return f
    }()

    private static let gbFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useGB]
        f.countStyle = .file
        return f
    }()

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = bytes >= 1_000_000_000 ? gbFormatter : mbFormatter
        return formatter.string(fromByteCount: bytes)
    }

    private func refreshDownloadedIDs() {
        let dir = offlineDir
        Task.detached(priority: .utility) { [weak self] in
            let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            var ids = Set<String>()
            var sizes: [String: Int64] = [:]
            for name in files where name.hasSuffix(".m4a") {
                let id = String(name.dropLast(4))
                ids.insert(id)
                let path = dir.appendingPathComponent(name).path
                if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                   let size = attrs[.size] as? NSNumber {
                    sizes[id] = size.int64Value
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.downloadedFileSizes = sizes
                self.downloadedIDs = ids
            }
        }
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
