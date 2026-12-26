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

    // Lyrics
    @Published var syncedLyrics: [SyncedLyricLine] = []
    @Published var plainLyrics: String?
    @Published var isLoadingLyrics: Bool = false

    // Isolated Real-Time FFT Visualizer (never triggers NowPlayingView body re-renders)
    let visualizer = VisualizerModel()
    var audioLevel: CGFloat = 0
    var bassLevel: CGFloat = 0
    var spectrumBars: [CGFloat] = Array(repeating: 0.06, count: 36)
    private var engineFFT: RealTimeFFTProcessor?
    @Published var dominantColors: [Color] = ArtworkColorExtractor.defaultTheme.palette
    @Published var accentColor: Color = ArtworkColorExtractor.defaultTheme.accent
    @Published var deepTintColor: Color = ArtworkColorExtractor.defaultTheme.deepTint

    // Audio / Video Mode
    @Published var isVideoMode: Bool = false
    @Published var isLoadingVideo: Bool = false
    @Published var videoPlayer: AVPlayer?

    // SponsorBlock
    @Published var sponsorSegments: [SponsorSegment] = []
    @Published var sponsorSkipNotice: String?

    // Sleep Timer
    @Published var sleepTimerOption: SleepTimerOption = .off
    @Published var sleepRemainingSeconds: TimeInterval = 0

    // AVAudioEngine DSP Stack
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let varispeed = AVAudioUnitVarispeed()
    private let reverb = AVAudioUnitReverb()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    private let eqFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    private var engineNodesAttached = false
    private var tapInstalled = false
    private var audioFile: AVAudioFile?
    private var currentLocalAudioURL: URL?
    private var seekFrameOffset: AVAudioFramePosition = 0
    private var scheduleToken: Int = 0
    private var isUsingEngine: Bool = false
    private var isUsingWebKit: Bool = false
    private var crossfadeTriggeredForToken: Int = -1

    // Fallback / Video AVPlayer
    private var fallbackPlayer: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var engineTimer: Timer?
    private var loadTask: Task<Void, Never>?
    private var precacheTask: Task<Void, Never>?
    private var dspHandoffTask: Task<Void, Never>?
    private var currentResolvedStream: ResolvedStream?
    private var skippedSegmentIDs: Set<UUID> = []

    private weak var library: LibraryStore?
    private var artworkImageCache: [String: UIImage] = [:]

    init() {
        configureAudioSession()
        configureEngineNodes()
        configureRemoteCommands()
        observeAudioInterruptions()
    }

    func attachLibrary(_ store: LibraryStore) {
        self.library = store
        applyDSPSettings()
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

    private func configureEngineNodes() {
        guard !engineNodesAttached else { return }
        engine.attach(playerNode)
        engine.attach(varispeed)
        engine.attach(reverb)
        engine.attach(eq)

        reverb.loadFactoryPreset(.largeHall2)
        reverb.wetDryMix = 0

        for (i, freq) in eqFrequencies.enumerated() {
            let band = eq.bands[i]
            band.frequency = freq
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
            if i == 0 {
                band.filterType = .lowShelf
            } else if i == eqFrequencies.count - 1 {
                band.filterType = .highShelf
            } else {
                band.filterType = .parametric
            }
        }
        engineNodesAttached = true
    }

    func applyDSPSettings() {
        guard let lib = library else { return }
        let gains = lib.eqBandGains
        let bassExtra = Float(lib.bassBoostAmount) // 0...8 dB

        for i in 0..<min(10, gains.count) {
            var g = gains[i]
            if i == 0 { g += bassExtra }
            else if i == 1 { g += bassExtra * 0.75 }
            else if i == 2 { g += bassExtra * 0.40 }
            eq.bands[i].gain = max(-12, min(12, g))
        }

        if lib.slowedReverbEnabled {
            varispeed.rate = 0.85
            reverb.wetDryMix = 32
        } else {
            varispeed.rate = 1.0
            reverb.wetDryMix = 0
        }

        let anyDSPActive = lib.eqPreset != .flat
            || lib.eqBandGains.contains { abs($0) > 0.1 }
            || lib.bassBoostAmount > 0.1
            || lib.slowedReverbEnabled

        if anyDSPActive && !isUsingEngine && !isVideoMode, let track = currentTrack {
            activateEngineLiveForDSP(track: track)
        }
    }

    private func activateEngineLiveForDSP(track: Track) {
        dspHandoffTask?.cancel()
        dspHandoffTask = Task {
            let resumeTime = self.currentTime
            let wasPlaying = self.isPlaying

            // 1. Check offline or temp cache first (instant!)
            if let lib = self.library, lib.isDownloaded(track.id) {
                let url = lib.localAudioURL(for: track.id)
                if FileManager.default.fileExists(atPath: url.path) {
                    self.hotSwapToEngine(localURL: url, track: track, seekTo: resumeTime, play: wasPlaying)
                    return
                }
            }
            if let cached = YouTubeMusicService.shared.cachedTempM4AIfExists(trackID: track.id) {
                self.hotSwapToEngine(localURL: cached, track: track, seekTo: resumeTime, play: wasPlaying)
                return
            }

            // 2. Download current M4A stream (e.g. JioSaavn 320 kbps ~0.5s) and hot-swap seamlessly
            guard let stream = self.currentResolvedStream, !stream.isHLS else { return }
            if let localFile = await YouTubeMusicService.shared.downloadToTempM4A(stream: stream, trackID: track.id) {
                guard !Task.isCancelled, self.currentTrack?.id == track.id, !self.isUsingEngine else { return }
                self.hotSwapToEngine(localURL: localFile, track: track, seekTo: self.currentTime, play: self.isPlaying)
            }
        }
    }

    private func hotSwapToEngine(localURL: URL, track: Track, seekTo time: TimeInterval, play: Bool) {
        // Stop AVPlayer cleanly without clearing currentTrack
        statusObserver?.invalidate()
        statusObserver = nil
        if let obs = timeObserver {
            fallbackPlayer?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
            endObserver = nil
        }
        fallbackPlayer?.pause()
        fallbackPlayer = nil

        beginLocalEnginePlayback(url: localURL, track: track)
        if time > 0.5 {
            seek(to: time)
        }
        if !play {
            pause()
        }
        AppLogger.shared.log(.stream, "Hot-swapped to AVAudioEngine DSP at \(Int(time))s")
    }

    private func observeAudioInterruptions() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            Task { @MainActor [weak self] in
                if type == .began {
                    self?.pause()
                } else if type == .ended {
                    let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    if AVAudioSession.InterruptionOptions(rawValue: optVal).contains(.shouldResume) {
                        self?.resume()
                    }
                }
            }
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

    // MARK: - Sleep Timer
    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimerOption = option
        if let sec = option.seconds, sec > 0 {
            sleepRemainingSeconds = sec
            AppLogger.shared.log(.info, "Sleep timer set: \(option.rawValue)")
        } else if option == .endOfTrack {
            sleepRemainingSeconds = 0
            AppLogger.shared.log(.info, "Sleep timer set: End of Track")
        } else {
            sleepRemainingSeconds = 0
        }
    }

    // MARK: - Queue & Playback Controls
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
        precacheNextTrack()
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
        if isVideoMode {
            videoPlayer?.pause()
        } else if isUsingWebKit {
            WebKitAudioEngine.shared.pause()
        } else if isUsingEngine {
            playerNode.pause()
        } else {
            fallbackPlayer?.pause()
        }
        isPlaying = false
        decayMeters()
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    func resume() {
        configureAudioSession()
        if isVideoMode {
            videoPlayer?.play()
        } else if isUsingWebKit {
            WebKitAudioEngine.shared.play()
        } else if isUsingEngine {
            if !engine.isRunning {
                try? engine.start()
            }
            playerNode.play()
        } else {
            fallbackPlayer?.play()
        }
        isPlaying = true
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    func seek(to time: TimeInterval) {
        let clamped = max(0, min(time, max(duration, 1)))
        if isVideoMode, let vp = videoPlayer {
            let cm = CMTime(seconds: clamped, preferredTimescale: 600)
            vp.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        } else if isUsingWebKit {
            WebKitAudioEngine.shared.seek(to: clamped)
        } else if isUsingEngine, let file = audioFile {
            let sampleRate = file.processingFormat.sampleRate
            let targetFrame = AVAudioFramePosition(clamped * sampleRate)
            let clampedFrame = max(0, min(targetFrame, max(0, file.length - 1024)))
            let remaining = AVAudioFrameCount(max(1, file.length - clampedFrame))
            let wasPlaying = isPlaying

            scheduleToken += 1
            let token = scheduleToken
            playerNode.stop()
            seekFrameOffset = clampedFrame
            playerNode.scheduleSegment(file, startingFrame: clampedFrame, frameCount: remaining, at: nil) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.scheduleToken == token, self.isUsingEngine, self.isPlaying else { return }
                    self.handleTrackEnded()
                }
            }
            if wasPlaying {
                if !engine.isRunning { try? engine.start() }
                playerNode.play()
            }
        } else {
            let cm = CMTime(seconds: clamped, preferredTimescale: 600)
            fallbackPlayer?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        currentTime = clamped
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    private func handleTrackEnded() {
        if sleepTimerOption == .endOfTrack {
            sleepTimerOption = .off
            pause()
            return
        }
        nextTrack()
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

    // MARK: - Audio / Video 1-Tap Toggle
    func setVideoMode(_ enabled: Bool) {
        guard let track = currentTrack else { return }
        if enabled == isVideoMode { return }

        if enabled {
            let resumeAt = currentTime
            isVideoMode = true
            isLoadingVideo = true
            if isUsingEngine { playerNode.pause() }
            fallbackPlayer?.pause()

            Task {
                guard let vStream = await YouTubeMusicService.shared.resolveVideoStream(videoID: track.id) else {
                    self.isLoadingVideo = false
                    self.isVideoMode = false
                    if self.isPlaying { self.resume() }
                    return
                }
                guard self.currentTrack?.id == track.id, self.isVideoMode else { return }
                let asset = AVURLAsset(url: vStream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": vStream.headers])
                let item = AVPlayerItem(asset: asset)
                let vp = AVPlayer(playerItem: item)
                self.videoPlayer = vp
                self.qualityBadge = vStream.bitrateLabel
                self.isLoadingVideo = false
                let cm = CMTime(seconds: resumeAt, preferredTimescale: 600)
                await vp.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
                if self.isPlaying {
                    vp.play()
                }
            }
        } else {
            let resumeAt = videoPlayer.map { CMTimeGetSeconds($0.currentTime()) } ?? currentTime
            videoPlayer?.pause()
            videoPlayer = nil
            isVideoMode = false
            isLoadingVideo = false
            if resumeAt.isFinite && resumeAt >= 0 {
                seek(to: resumeAt)
            }
            if isPlaying { resume() }
        }
    }

    // MARK: - Core Playback Start
    private func startPlayback(of track: Track, expandRadioIfNeeded: Bool) {
        loadTask?.cancel()
        cleanupAllPlayers()

        currentTrack = track
        isLoadingStream = true
        isVideoMode = false
        isLoadingVideo = false
        errorMessage = nil
        currentTime = 0
        duration = track.durationSeconds
        syncedLyrics = []
        plainLyrics = nil
        sponsorSegments = []
        sponsorSkipNotice = nil
        skippedSegmentIDs = []
        library?.recordPlayed(track)
        updateNowPlayingInfo()
        AppLogger.shared.log(.info, "Playing '\(track.title)' by \(track.artist) [\(track.id)]")

        // Parallel Lyrics fetch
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

        // Parallel SponsorBlock fetch
        if library?.sponsorBlockEnabled ?? true {
            Task {
                let segs = await SponsorBlockService.shared.fetchSegments(videoID: track.id)
                if self.currentTrack?.id == track.id {
                    self.sponsorSegments = segs
                }
            }
        }

        loadLockScreenArtworkAndPalette(for: track)

        loadTask = Task {
            configureAudioSession()

            // 1. Offline downloaded file check
            if let lib = library, lib.isDownloaded(track.id) {
                let localURL = lib.localAudioURL(for: track.id)
                if FileManager.default.fileExists(atPath: localURL.path) {
                    self.qualityBadge = "Offline AAC"
                    AppLogger.shared.log(.stream, "Playing offline file for \(track.id)")
                    self.beginLocalEnginePlayback(url: localURL, track: track)
                    self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                    return
                }
            }

            // 2. Instant pre-cached temp M4A check (0.0s start!)
            if let cached = YouTubeMusicService.shared.cachedTempM4AIfExists(trackID: track.id) {
                self.qualityBadge = (library?.preferMaxQuality ?? true) ? "AAC Cached HQ" : "AAC Cached"
                AppLogger.shared.log(.stream, "Instant 0.0s playback from pre-cache for \(track.id)")
                self.beginLocalEnginePlayback(url: cached, track: track)
                self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                return
            }

            // 3. Try JioSaavn 320 kbps AAC first when Max Quality is enabled, with seamless Vektor YouTube InnerTube fallback
            let maxQ = library?.preferMaxQuality ?? true
            var candidates: [ResolvedStream] = []
            if maxQ, let saavn = await JioSaavnService.shared.resolve320Stream(
                title: track.title,
                artist: track.artist,
                expectedDuration: track.durationSeconds
            ) {
                candidates.append(saavn)
            }
            if candidates.isEmpty {
                candidates = await YouTubeMusicService.shared.resolveAudioStreams(videoID: track.id, preferMaxQuality: maxQ)
            }
            guard !candidates.isEmpty else {
                if !Task.isCancelled {
                    self.errorMessage = "Stream unavailable. Tap to retry."
                    self.isPlaying = false
                    self.isLoadingStream = false
                }
                return
            }
            guard !Task.isCancelled else { return }

            let hasCustomEQ = (library?.eqBandGains ?? []).contains { abs($0) > 0.1 }
            let needsEngine = (library?.eqPreset ?? .flat) != .flat
                || hasCustomEQ
                || (library?.bassBoostAmount ?? 0) > 0.1
                || (library?.slowedReverbEnabled ?? false)
                || (library?.crossfadeSeconds ?? 0) > 0.1

            self.currentResolvedStream = candidates.first

            // Fastest path: instant native AVPlayer streaming (<0.4s start) for BOTH direct M4A & HLS when DSP is flat!
            if !needsEngine, let first = candidates.first {
                let rest = Array(candidates.dropFirst())
                self.qualityBadge = first.bitrateLabel
                AppLogger.shared.log(.stream, "Instant native stream [\(first.sourceName)] -> \(first.bitrateLabel)")
                self.beginFallbackAVPlayer(url: first.url, headers: first.headers, track: track, remainingCandidates: rest)
                self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                return
            }

            // DSP path (10-Band EQ / Bass Boost / Slowed+Reverb / Crossfade): download verified M4A to temp cache -> AVAudioEngine
            let m4aList = candidates.filter { !$0.isHLS }
            for cand in m4aList {
                guard !Task.isCancelled else { return }
                if let localFile = await YouTubeMusicService.shared.downloadToTempM4A(stream: cand, trackID: track.id) {
                    guard !Task.isCancelled else { return }
                    self.qualityBadge = cand.bitrateLabel
                    self.beginLocalEnginePlayback(url: localFile, track: track)
                    self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                    return
                }
            }

            // Automatic fallback to instant native AVPlayer streaming if DSP download failed
            if let first = candidates.first {
                guard !Task.isCancelled else { return }
                self.qualityBadge = first.bitrateLabel
                AppLogger.shared.log(.stream, "Fallback instant native stream [\(first.sourceName)] -> \(first.bitrateLabel)")
                self.beginFallbackAVPlayer(url: first.url, headers: first.headers, track: track, remainingCandidates: Array(candidates.dropFirst()))
                self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                return
            }

            if !Task.isCancelled {
                self.errorMessage = "Stream unavailable. Tap to retry."
                self.isPlaying = false
                self.isLoadingStream = false
            }
        }
    }

    private func postStartTasks(track: Track, expandRadio: Bool) {
        if expandRadio && (library?.autoplayEnabled ?? true) {
            Task {
                await self.appendRadioTracks(seedID: track.id)
                self.precacheNextTrack()
            }
        } else {
            precacheNextTrack()
        }
    }

    private func precacheNextTrack() {
        precacheTask?.cancel()
        let nextIdx = currentIndex + 1
        guard queue.indices.contains(nextIdx) else { return }
        let nextTrack = queue[nextIdx]
        if library?.isDownloaded(nextTrack.id) == true { return }
        let maxQ = library?.preferMaxQuality ?? true
        precacheTask = Task.detached(priority: .utility) {
            await YouTubeMusicService.shared.precacheTrack(videoID: nextTrack.id, preferMaxQuality: maxQ)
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

    // MARK: - AVAudioEngine Local M4A Playback (10-Band EQ + Bass Boost + Slowed/Reverb + Beat Visualizer)
    private func beginLocalEnginePlayback(url: URL, track: Track) {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            guard format.sampleRate > 0 && format.channelCount > 0 else {
                beginFallbackAVPlayer(url: url, track: track)
                return
            }

            audioFile = file
            currentLocalAudioURL = url
            duration = Double(file.length) / format.sampleRate
            seekFrameOffset = 0
            isUsingEngine = true

            if tapInstalled {
                engine.mainMixerNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            playerNode.stop()
            engine.stop()

            engine.connect(playerNode, to: varispeed, format: format)
            engine.connect(varispeed, to: reverb, format: format)
            engine.connect(reverb, to: eq, format: format)
            engine.connect(eq, to: engine.mainMixerNode, format: format)

            applyDSPSettings()

            let mixerFormat = engine.mainMixerNode.outputFormat(forBus: 0)
            if mixerFormat.sampleRate > 0 && mixerFormat.channelCount > 0 {
                let fft = RealTimeFFTProcessor { [weak self] bars in
                    Task { @MainActor [weak self] in
                        guard let self, self.isPlaying else { return }
                        self.visualizer.update(bars: bars, realFFT: true)
                    }
                }
                self.engineFFT = fft
                let sr = mixerFormat.sampleRate
                engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: mixerFormat) { [weak self] buffer, _ in
                    self?.processAudioMeterBuffer(buffer, fft: fft, sampleRate: sr)
                }
                tapInstalled = true
            }

            engine.prepare()
            try engine.start()

            // Smooth crossfade-in if crossfade enabled
            let cf = library?.crossfadeSeconds ?? 0
            engine.mainMixerNode.outputVolume = cf > 0 ? 0.15 : 1.0

            scheduleToken += 1
            let token = scheduleToken
            crossfadeTriggeredForToken = -1
            playerNode.scheduleFile(file, at: nil) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.scheduleToken == token, self.isUsingEngine, self.isPlaying else { return }
                    self.handleTrackEnded()
                }
            }
            playerNode.play()
            if cf > 0 {
                fadeInMainMixer(duration: min(cf * 0.5, 2.0))
            }

            isPlaying = true
            isLoadingStream = false
            startEngineProgressTimer()
            updateNowPlayingInfo()
            syncLiveActivity(force: true)
            AppLogger.shared.log(.stream, "AVAudioEngine active (\(Int(format.sampleRate)) Hz, 10-Band EQ + Visualizer)")
        } catch {
            AppLogger.shared.log(.warn, "AVAudioEngine init fallback: \(error.localizedDescription)")
            beginFallbackAVPlayer(url: url, track: track)
        }
    }

    private func fadeInMainMixer(duration: Double) {
        let steps = 12
        let interval = duration / Double(steps)
        Task {
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                self.engine.mainMixerNode.outputVolume = min(1.0, Float(step) / Float(steps))
            }
        }
    }

    private nonisolated func processAudioMeterBuffer(_ buffer: AVAudioPCMBuffer, fft: RealTimeFFTProcessor, sampleRate: Double) {
        guard let chData = buffer.floatChannelData?[0] else { return }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }
        fft.processSamples(chData, count: frameCount, sampleRate: sampleRate)
    }

    private func decayMeters() {
        audioLevel = 0
        bassLevel = 0
        visualizer.reset()
    }

    private func startEngineProgressTimer() {
        engineTimer?.invalidate()
        engineTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onEngineTick()
            }
        }
    }

    private func onEngineTick() {
        guard isPlaying else { return }

        if isVideoMode, let vp = videoPlayer {
            let sec = CMTimeGetSeconds(vp.currentTime())
            if sec.isFinite && sec >= 0 { currentTime = sec }
        } else if isUsingEngine,
                  let nodeTime = playerNode.lastRenderTime,
                  let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
                  let file = audioFile {
            let sr = file.processingFormat.sampleRate
            if sr > 0 {
                let playedFrames = seekFrameOffset + playerTime.sampleTime
                let sec = max(0, Double(playedFrames) / sr)
                if sec.isFinite {
                    currentTime = min(sec, duration)
                }
            }
        }

        // SponsorBlock auto-skip
        if (library?.sponsorBlockEnabled ?? true) && !sponsorSegments.isEmpty {
            for seg in sponsorSegments where !skippedSegmentIDs.contains(seg.id) {
                if currentTime >= seg.start && currentTime < seg.end - 0.5 {
                    skippedSegmentIDs.insert(seg.id)
                    seek(to: seg.end)
                    let nice = seg.category.replacingOccurrences(of: "_", with: " ").capitalized
                    sponsorSkipNotice = "Skipped \(nice)"
                    AppLogger.shared.log(.info, "SponsorBlock skipped \(nice) (\(Int(seg.start))s -> \(Int(seg.end))s)")
                    Task {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        if self.sponsorSkipNotice == "Skipped \(nice)" {
                            self.sponsorSkipNotice = nil
                        }
                    }
                    break
                }
            }
        }

        // Crossfade trigger near end of track
        let cf = library?.crossfadeSeconds ?? 0
        if cf > 0 && isUsingEngine && !isVideoMode && duration > cf + 4 {
            let remaining = duration - currentTime
            if remaining <= cf && remaining > 0.2 {
                engine.mainMixerNode.outputVolume = Float(max(0.05, remaining / cf))
                if remaining <= 0.6 && crossfadeTriggeredForToken != scheduleToken {
                    crossfadeTriggeredForToken = scheduleToken
                    handleTrackEnded()
                    return
                }
            }
        }

        // Sleep timer tick
        if sleepTimerOption != .off && sleepTimerOption != .endOfTrack {
            sleepRemainingSeconds = max(0, sleepRemainingSeconds - 0.2)
            if sleepRemainingSeconds <= 0 {
                sleepTimerOption = .off
                pause()
                AppLogger.shared.log(.info, "Sleep timer finished — playback paused")
                return
            }
        }

        updateNowPlayingElapsedOnly()
        syncLiveActivity(force: false)
    }

    // MARK: - Instant Streaming AVPlayer (HLS with HTTP headers + zero-stall instant start)
    private func beginFallbackAVPlayer(url: URL, headers: [String: String] = [:], track: Track, remainingCandidates: [ResolvedStream] = []) {
        isUsingEngine = false
        let item: AVPlayerItem
        if !headers.isEmpty && !url.isFileURL {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        item.preferredForwardBufferDuration = 2.0
        AVPlayerSpectrumTap.attach(to: item) { [weak self] bars in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.visualizer.update(bars: bars, realFFT: true)
            }
        }

        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observedItem.status {
                case .readyToPlay:
                    self.isLoadingStream = false
                    AppLogger.shared.log(.stream, "AVPlayerItem readyToPlay (instant start)")
                case .failed:
                    let nsErr = observedItem.error as NSError?
                    let errLogCode = observedItem.errorLog()?.events.last?.errorStatusCode ?? 0
                    let detail = nsErr.map { "\($0.domain) (\($0.code), http=\(errLogCode)): \($0.localizedDescription)" } ?? "Unknown AVPlayer error (http=\(errLogCode))"
                    AppLogger.shared.log(.error, "AVPlayerItem failed: \(detail)")
                    if let nextCand = remainingCandidates.first, self.currentTrack?.id == track.id {
                        AppLogger.shared.log(.stream, "Auto-switching to backup [\(nextCand.sourceName)]...")
                        let tail = Array(remainingCandidates.dropFirst())
                        self.qualityBadge = nextCand.bitrateLabel
                        self.beginFallbackAVPlayer(url: nextCand.url, headers: nextCand.headers, track: track, remainingCandidates: tail)
                    } else if self.currentTrack?.id == track.id {
                        self.errorMessage = "Playback failed. Tap to retry."
                        self.isPlaying = false
                        self.isLoadingStream = false
                    }
                default:
                    break
                }
            }
        }

        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = false
        self.fallbackPlayer = avPlayer

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            let sec = CMTimeGetSeconds(cmTime)
            let itemDur = avPlayer.currentItem?.duration
            let playingNow = (avPlayer.timeControlStatus == .playing)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if sec.isFinite && sec >= 0 { self.currentTime = sec }
                if let itemDur {
                    let d = CMTimeGetSeconds(itemDur)
                    if d.isFinite && d > 0 { self.duration = d }
                }
                if self.isLoadingStream && playingNow {
                    self.isLoadingStream = false
                }
                // Only if HLS stream doesn't expose an AVAssetTrack for real FFT tap, gently animate isolated visualizer
                if playingNow && !self.visualizer.isRealFFTActive {
                    let count = self.visualizer.bars.count
                    var subtle = [CGFloat](repeating: 0.08, count: count)
                    for i in 0..<count {
                        let f = Double(i)
                        let v = 0.28 + sin(sec * 4.5 + f * 0.35) * 0.16 + cos(sec * 7.2 - f * 0.55) * 0.12
                        subtle[i] = CGFloat(min(0.75, max(0.08, v)))
                    }
                    self.visualizer.update(bars: subtle, realFFT: false)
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
                self?.handleTrackEnded()
            }
        }

        avPlayer.play()
        isPlaying = true
        isLoadingStream = false
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    private func syncLiveActivity(force: Bool) {
        if library?.dynamicIslandEnabled == false {
            LiveActivityManager.shared.endAll()
            return
        }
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

    // MARK: - Unbreakable WebKit Audio Engine (Zero-403 Safari/BotGuard Fallback)
    private func beginWebKitPlayback(track: Track) {
        cleanupAllPlayers()
        configureAudioSession()
        isUsingWebKit = true
        isLoadingStream = true
        isPlaying = true
        errorMessage = nil
        qualityBadge = "WebKit HQ"

        let wk = WebKitAudioEngine.shared
        wk.onReady = { [weak self] in
            guard let self, self.currentTrack?.id == track.id else { return }
            self.isLoadingStream = false
            self.isPlaying = true
            self.updateNowPlayingInfo()
        }
        wk.onTimeUpdate = { [weak self] ct, dur, playing in
            guard let self, self.currentTrack?.id == track.id, self.isUsingWebKit else { return }
            if ct.isFinite && ct >= 0 { self.currentTime = ct }
            if dur.isFinite && dur > 0 { self.duration = dur }
            if playing {
                self.isLoadingStream = false
                let phase = sin(ct * 6.0) * 0.22 + 0.32
                self.bassLevel = CGFloat(phase)
                self.audioLevel = CGFloat(phase)
            }
            self.updateNowPlayingElapsedOnly()
            self.syncLiveActivity(force: false)
        }
        wk.onEnded = { [weak self] in
            guard let self, self.currentTrack?.id == track.id, self.isUsingWebKit else { return }
            self.handleTrackEnded()
        }
        wk.onCapturedAudioURL = { url in
            YouTubeMusicService.shared.registerCapturedAudioURL(url, for: track.id)
        }
        wk.load(videoID: track.id)
    }

    private func cleanupAllPlayers() {
        dspHandoffTask?.cancel()
        scheduleToken += 1
        engineTimer?.invalidate()
        engineTimer = nil
        playerNode.stop()
        isUsingEngine = false
        if isUsingWebKit {
            WebKitAudioEngine.shared.stop()
            isUsingWebKit = false
        }
        audioFile = nil
        videoPlayer?.pause()
        videoPlayer = nil

        statusObserver?.invalidate()
        statusObserver = nil
        if let obs = timeObserver {
            fallbackPlayer?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
            endObserver = nil
        }
        fallbackPlayer?.pause()
        fallbackPlayer = nil
        decayMeters()
    }

    // MARK: - Artwork Cache + Dynamic Vibrant Theme + Guaranteed Lock Screen Artwork
    private func loadLockScreenArtworkAndPalette(for track: Track) {
        if let cached = artworkImageCache[track.id] {
            let theme = ArtworkColorExtractor.extractMonotoneTheme(from: cached)
            self.dominantColors = theme.palette
            self.accentColor = theme.accent
            self.deepTintColor = theme.deepTint
            updateNowPlayingInfo()
            return
        }

        var candidateURLs: [URL] = []
        if let hi = track.highResArtworkURL { candidateURLs.append(hi) }
        if !track.artworkURL.isEmpty, let raw = URL(string: track.artworkURL), !candidateURLs.contains(raw) {
            candidateURLs.append(raw)
        }
        if let ytFallback = URL(string: "https://i.ytimg.com/vi/\(track.id)/hqdefault.jpg"), !candidateURLs.contains(ytFallback) {
            candidateURLs.append(ytFallback)
        }
        guard !candidateURLs.isEmpty else { return }

        Task.detached(priority: .userInitiated) {
            var loadedImage: UIImage? = nil
            for u in candidateURLs {
                var req = URLRequest(url: u)
                req.timeoutInterval = 10
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                   let img = UIImage(data: data), img.size.width > 16 {
                    // Render to crisp 600x600 sRGB bitmap so iOS Lock Screen MediaRemote NEVER shows a grey box
                    let targetSize = CGSize(width: 600, height: 600)
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1.0
                    format.opaque = true
                    let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
                    let rendered = renderer.image { _ in
                        let aspect = max(targetSize.width / img.size.width, targetSize.height / img.size.height)
                        let drawW = img.size.width * aspect
                        let drawH = img.size.height * aspect
                        let drawRect = CGRect(
                            x: (targetSize.width - drawW) * 0.5,
                            y: (targetSize.height - drawH) * 0.5,
                            width: drawW,
                            height: drawH
                        )
                        img.draw(in: drawRect)
                    }
                    loadedImage = rendered
                    break
                }
            }

            if let img = loadedImage {
                let theme = ArtworkColorExtractor.extractMonotoneTheme(from: img)
                await MainActor.run {
                    self.artworkImageCache[track.id] = img
                    if self.currentTrack?.id == track.id {
                        withAnimation(.easeInOut(duration: 0.45)) {
                            self.dominantColors = theme.palette
                            self.accentColor = theme.accent
                            self.deepTintColor = theme.deepTint
                        }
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
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else {
            updateNowPlayingInfo()
            return
        }
        if info[MPMediaItemPropertyArtwork] == nil, let track = currentTrack, let img = artworkImageCache[track.id] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
