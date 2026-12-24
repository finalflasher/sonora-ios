import Foundation
import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class AudioPlayerManager: ObservableObject {
    @Published var currentTrack: Track?
    @Published var queue: [Track] = []
    @Published var currentIndex: Int = 0
    @Published var isPlaying: Bool = false
    @Published var isLoadingStream: Bool = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var qualityBadge: String = "AAC"
    @Published var repeatMode: RepeatMode = .off
    @Published var isShuffleEnabled: Bool = false
    @Published var errorMessage: String?

    @Published var syncedLyrics: [SyncedLyricLine] = []
    @Published var plainLyrics: String?
    @Published var isLoadingLyrics: Bool = false

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    private weak var library: LibraryStore?
    private var artworkImageCache: [String: UIImage] = [:]

    init() {
        configureAudioSession()
        configureRemoteCommands()
    }

    func attachLibrary(_ store: LibraryStore) {
        self.library = store
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            AppLogger.shared.log(.warn, "AVAudioSession error: \(error.localizedDescription)")
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextTrack() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let posEvent = event as? MPChangePlaybackPositionCommandEvent {
                Task { @MainActor in self?.seek(to: posEvent.positionTime) }
                return .success
            }
            return .commandFailed
        }
    }

    func play(track: Track, in contextQueue: [Track]? = nil) {
        if let ctx = contextQueue, !ctx.isEmpty {
            queue = ctx
            currentIndex = ctx.firstIndex(where: { $0.id == track.id }) ?? 0
        } else {
            queue = [track]
            currentIndex = 0
        }
        startPlayback(of: track, expandRadioIfNeeded: contextQueue == nil || (contextQueue?.count ?? 0) <= 1)
    }

    func playNext(_ track: Track) {
        guard !queue.isEmpty else {
            play(track: track)
            return
        }
        let insertIdx = min(currentIndex + 1, queue.count)
        queue.insert(track, at: insertIdx)
    }

    func addToQueue(_ track: Track) {
        guard !queue.isEmpty else {
            play(track: track)
            return
        }
        queue.append(track)
    }

    func jumpToQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        startPlayback(of: queue[index], expandRadioIfNeeded: false)
    }

    func removeFromQueue(at offsets: IndexSet) {
        queue.remove(atOffsets: offsets)
        if currentIndex >= queue.count {
            currentIndex = max(0, queue.count - 1)
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    func resume() {
        configureAudioSession()
        player?.play()
        isPlaying = true
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    func seek(to time: TimeInterval) {
        let clamped = max(0, min(time, max(duration, 1)))
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    func nextTrack() {
        guard !queue.isEmpty else { return }
        if repeatMode == .one {
            seek(to: 0)
            resume()
            return
        }

        if isShuffleEnabled && queue.count > 1 {
            var nextIdx = Int.random(in: 0..<queue.count)
            if nextIdx == currentIndex {
                nextIdx = (currentIndex + 1) % queue.count
            }
            currentIndex = nextIdx
            startPlayback(of: queue[currentIndex], expandRadioIfNeeded: false)
            return
        }

        if currentIndex + 1 < queue.count {
            currentIndex += 1
            startPlayback(of: queue[currentIndex], expandRadioIfNeeded: false)
        } else if repeatMode == .all {
            currentIndex = 0
            startPlayback(of: queue[0], expandRadioIfNeeded: false)
        } else if (library?.autoplayEnabled ?? true), let cur = currentTrack {
            Task {
                let radio = await YouTubeMusicService.shared.fetchRadioQueue(
                    seedVideoID: cur.id,
                    filterAI: library?.filterAICovers ?? true
                )
                if !radio.isEmpty {
                    let existing = Set(self.queue.map(\.id))
                    let fresh = radio.filter { !existing.contains($0.id) }
                    if !fresh.isEmpty {
                        self.queue.append(contentsOf: fresh)
                        self.currentIndex += 1
                        self.startPlayback(of: self.queue[self.currentIndex], expandRadioIfNeeded: false)
                    }
                }
            }
        } else {
            pause()
        }
    }

    func previousTrack() {
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard !queue.isEmpty else { return }
        if currentIndex > 0 {
            currentIndex -= 1
            startPlayback(of: queue[currentIndex], expandRadioIfNeeded: false)
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            startPlayback(of: queue[currentIndex], expandRadioIfNeeded: false)
        } else {
            seek(to: 0)
        }
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    private func startPlayback(of track: Track, expandRadioIfNeeded: Bool) {
        loadTask?.cancel()
        cleanupPlayerObservers()

        currentTrack = track
        isLoadingStream = true
        errorMessage = nil
        currentTime = 0
        duration = track.durationSeconds
        syncedLyrics = []
        plainLyrics = nil
        library?.recordPlayed(track)
        updateNowPlayingInfo()
        AppLogger.shared.log(.info, "Playing '\(track.title)' by \(track.artist) [\(track.id)]")

        isLoadingLyrics = true
        Task {
            let result = await LyricsService.shared.fetchLyrics(
                title: track.title,
                artist: track.artist,
                duration: track.durationSeconds
            )
            if self.currentTrack?.id == track.id {
                self.syncedLyrics = result.synced
                self.plainLyrics = result.plain
                self.isLoadingLyrics = false
            }
        }

        loadLockScreenArtwork(for: track)

        loadTask = Task {
            configureAudioSession()

            if let lib = library, lib.isDownloaded(track.id) {
                let localURL = lib.localAudioURL(for: track.id)
                if FileManager.default.fileExists(atPath: localURL.path) {
                    self.qualityBadge = "Offline AAC"
                    AppLogger.shared.log(.stream, "Playing offline cached file for \(track.id)")
                    self.beginAVPlayer(url: localURL, headers: [:], track: track)
                    if expandRadioIfNeeded && (library?.autoplayEnabled ?? true) {
                        await self.appendRadioTracks(seedID: track.id)
                    }
                    return
                }
            }

            guard let resolved = await YouTubeMusicService.shared.resolveAudioStream(videoID: track.id) else {
                if !Task.isCancelled {
                    self.isLoadingStream = false
                    self.isPlaying = false
                    self.errorMessage = "Could not load stream. Tap to retry."
                }
                return
            }

            guard !Task.isCancelled else { return }
            self.qualityBadge = resolved.bitrateLabel
            self.beginAVPlayer(url: resolved.url, headers: resolved.headers, track: track)

            if expandRadioIfNeeded && (library?.autoplayEnabled ?? true) {
                await self.appendRadioTracks(seedID: track.id)
            }
        }
    }

    private func appendRadioTracks(seedID: String) async {
        let radio = await YouTubeMusicService.shared.fetchRadioQueue(
            seedVideoID: seedID,
            filterAI: library?.filterAICovers ?? true
        )
        guard currentTrack?.id == seedID else { return }
        let existing = Set(queue.map(\.id))
        let fresh = radio.filter { !existing.contains($0.id) }
        if !fresh.isEmpty {
            queue.append(contentsOf: fresh.prefix(15))
        }
    }

    private func beginAVPlayer(url: URL, headers: [String: String], track: Track) {
        let asset: AVURLAsset
        if headers.isEmpty {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let item = AVPlayerItem(asset: asset)

        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observedItem.status {
                case .readyToPlay:
                    AppLogger.shared.log(.stream, "AVPlayerItem readyToPlay!")
                case .failed:
                    let baseErr = observedItem.error?.localizedDescription ?? "Unknown AVPlayer error"
                    let lastLog = observedItem.errorLog()?.events.last
                    let detail = lastLog.map { "code=\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? ""
                    AppLogger.shared.log(.error, "AVPlayerItem failed: \(baseErr) \(detail)")
                    self.errorMessage = "Playback failed. Tap to retry."
                    self.isPlaying = false
                    self.isLoadingStream = false
                default:
                    break
                }
            }
        }

        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        self.player = avPlayer

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            let sec = CMTimeGetSeconds(cmTime)
            let itemDur = avPlayer.currentItem?.duration
            let playingNow = (avPlayer.timeControlStatus == .playing)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if sec.isFinite && sec >= 0 {
                    self.currentTime = sec
                }
                if let itemDur {
                    let d = CMTimeGetSeconds(itemDur)
                    if d.isFinite && d > 0 {
                        self.duration = d
                    }
                }
                if self.isLoadingStream && playingNow {
                    self.isLoadingStream = false
                }
                self.updateNowPlayingElapsedOnly()
                self.syncLiveActivity(force: false)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.nextTrack()
            }
        }

        avPlayer.play()
        isPlaying = true
        isLoadingStream = false
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    private func syncLiveActivity(force: Bool) {
        guard let track = currentTrack else { return }
        LiveActivityManager.shared.startOrUpdate(
            track: track,
            isPlaying: isPlaying,
            currentTime: currentTime,
            duration: duration > 0 ? duration : track.durationSeconds,
            qualityBadge: qualityBadge,
            force: force
        )
    }

    private func cleanupPlayerObservers() {
        statusObserver?.invalidate()
        statusObserver = nil
        if let obs = timeObserver {
            player?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
            endObserver = nil
        }
        player?.pause()
        player = nil
    }

    private func loadLockScreenArtwork(for track: Track) {
        if artworkImageCache[track.id] != nil {
            updateNowPlayingInfo()
            return
        }
        guard let url = track.highResArtworkURL else { return }
        Task.detached(priority: .utility) {
            if let (data, _) = try? await URLSession.shared.data(from: url),
               let img = UIImage(data: data) {
                await MainActor.run {
                    self.artworkImageCache[track.id] = img
                    if self.currentTrack?.id == track.id {
                        self.updateNowPlayingInfo()
                    }
                }
            }
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album.isEmpty ? "Sonora" : track.album,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : track.durationSeconds,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let img = artworkImageCache[track.id] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlayingElapsedOnly() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
