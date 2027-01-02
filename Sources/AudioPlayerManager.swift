import Foundation
import AVFoundation
import AudioToolbox
import CoreMedia
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class AudioPlayerManager: ObservableObject {
    @Published var currentTrack: Track?
    @Published var queue: [Track] = []
    @Published var currentIndex: Int = 0
    @Published var isPlaying: Bool = false {
        didSet {
            if isPlaying != oldValue {
                visualizer.setPlaybackActive(isPlaying)
            }
        }
    }
    @Published var isLoadingStream: Bool = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published private(set) var audioQuality: AudioQualityInfo = .unknown
    @Published var qualityBadge: String = "—"
    @Published var repeatMode: RepeatMode = .off
    @Published var isShuffleEnabled: Bool = false {
        didSet {
            if !isRestoringPlaybackState {
                savePlaybackState(immediate: true)
            }
        }
    }
    @Published var isRadioMixActive: Bool = false
    @Published var isLoadingRadioMix: Bool = false
    @Published var errorMessage: String?

    // Lyrics
    @Published var syncedLyrics: [SyncedLyricLine] = []
    @Published var plainLyrics: String?
    @Published var lyricsSource: String?
    @Published var lyricSyncOffset: Double = 0.0
    @Published var isLoadingLyrics: Bool = false

    // Isolated Real-Time FFT Visualizer (never triggers NowPlayingView body re-renders)
    let visualizer = VisualizerModel()
    var audioLevel: CGFloat = 0
    var bassLevel: CGFloat = 0
    var spectrumBars: [CGFloat] = Array(repeating: 0.06, count: 36)
    private var engineFFT: RealTimeFFTProcessor?
    private var isVisualizerVisible: Bool = false
    private var activeVisualizerOwnerID: UUID? = nil
    private var isDismissDragging: Bool = false
    private var isAppInForeground: Bool = true
    private var shouldResumeAfterInterruption: Bool = false
    private var isUserPaused: Bool = false
    private var tapRemovalTask: Task<Void, Never>?

    private var isVisualizerEffectivelyActive: Bool {
        isVisualizerVisible && !isDismissDragging && isAppInForeground
    }
    @Published var dominantColors: [Color] = ArtworkColorExtractor.defaultTheme.palette
    @Published var accentColor: Color = ArtworkColorExtractor.defaultTheme.accent
    @Published var secondaryAccentColor: Color = ArtworkColorExtractor.defaultTheme.secondaryAccent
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

    // AVAudioEngine DSP Stack (Dual-PlayerNode Gapless Crossfade Graph)
    private let engine = AVAudioEngine()
    private let playerNodeA = AVAudioPlayerNode()
    private let playerNodeB = AVAudioPlayerNode()
    private let crossfadeMixer = AVAudioMixerNode()
    private var activePlayerNodeIndex: Int = 0
    private var playerNode: AVAudioPlayerNode { activePlayerNodeIndex == 0 ? playerNodeA : playerNodeB }
    private var inactivePlayerNode: AVAudioPlayerNode { activePlayerNodeIndex == 0 ? playerNodeB : playerNodeA }
    private var engineGraphFormat: AVAudioFormat?
    private var fadingOutEngineNode: AVAudioPlayerNode?
    private let varispeed = AVAudioUnitVarispeed()
    private let reverb = AVAudioUnitReverb()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    private let dynamicsLimiter: AVAudioUnitEffect = {
        let desc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        return AVAudioUnitEffect(audioComponentDescription: desc)
    }()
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

    // True Overlapping Crossfade Engine + Rapid-Skip Generation Guard
    private var fadingOutPlayer: AVPlayer?
    private var crossfadeTask: Task<Void, Never>?
    private var autoCrossfadeTriggeredTrackID: String?
    private var playbackGeneration: Int = 0

    // Fallback / Video AVPlayer
    private var fallbackPlayer: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var accessLogObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var qualityInspectTask: Task<Void, Never>?
    private var hasVerifiedAudioTrackBitrate: Bool = false
    nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var routeChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var engineConfigObserver: NSObjectProtocol?
    nonisolated(unsafe) private var appBackgroundObserver: NSObjectProtocol?
    nonisolated(unsafe) private var appForegroundObserver: NSObjectProtocol?
    nonisolated(unsafe) private var appTerminateObserver: NSObjectProtocol?
    private var didAttemptPlaybackRestore: Bool = false
    private var isRestoringPlaybackState: Bool = false
    private var pendingAVPlayerSeek: TimeInterval?
    private var pendingRestoreTrackID: String?
    private var radioTrackIDs: Set<String> = []

    private var hasUpcomingRadioTracks: Bool {
        guard currentIndex + 1 < queue.count else { return false }
        return queue[(currentIndex + 1)...].contains { radioTrackIDs.contains($0.id) }
    }
    private var lastPlaybackPersistTime: CFAbsoluteTime = 0
    private var engineTimer: Timer?
    private var loadTask: Task<Void, Never>?
    private var precacheTask: Task<Void, Never>?
    private var dspHandoffTask: Task<Void, Never>?
    private var radioAIEnrichTask: Task<Void, Never>?
    private var radioTopUpAttempts: Int = 0
    private var currentResolvedStream: ResolvedStream?
    private var skippedSegmentIDs: Set<UUID> = []

    private weak var library: LibraryStore?
    private let artworkImageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 40
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()
    /// Strongly retains the active track's 600x600 sRGB artwork so iOS background NSCache eviction
    /// never blanks Lock Screen or Dynamic Island mid-song.
    private var currentArtworkTrackID: String?
    private var currentArtworkImage: UIImage?
    private var artworkLoadTask: Task<Void, Never>?
    private var artworkGeneration: Int = 0

    /// Standard 600x600 Sonora placeholder used only while genuinely loading or when a track has no artwork URL.
    private static let placeholderArtworkImage: UIImage = {
        let size = CGSize(width: 600, height: 600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let colors = [
                UIColor(red: 0.16, green: 0.15, blue: 0.20, alpha: 1.0).cgColor,
                UIColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1.0).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                ctx.cgContext.drawLinearGradient(
                    grad,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }
            let cfg = UIImage.SymbolConfiguration(pointSize: 180, weight: .medium)
            if let sym = UIImage(systemName: "music.note", withConfiguration: cfg)?
                .withTintColor(UIColor.white.withAlphaComponent(0.32), renderingMode: .alwaysOriginal) {
                let s = sym.size
                sym.draw(in: CGRect(
                    x: (size.width - s.width) * 0.5,
                    y: (size.height - s.height) * 0.5,
                    width: s.width,
                    height: s.height
                ))
            }
        }
    }()

    init() {
        configureAudioSession()
        configureEngineNodes()
        configureRemoteCommands()
        observeAudioInterruptions()
        observeAudioRouteChanges()
        observeAppLifecycleForPersistence()
    }

    deinit {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = routeChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = engineConfigObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = appBackgroundObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = appTerminateObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func attachLibrary(_ store: LibraryStore) {
        self.library = store
        syncEQProfileForCurrentRoute(applyToEngine: true)
        restorePersistedPlaybackIfNeeded()
    }

    static func currentOutputDescriptor() -> AudioOutputDescriptor {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let primary = outputs.first else {
            return .builtInDefault
        }
        let portType = primary.portType
        if portType == .builtInSpeaker || portType == .builtInReceiver {
            return .builtInDefault
        }
        let rawUID = primary.uid.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = primary.portName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stableSuffix = !rawUID.isEmpty ? rawUID : (!rawName.isEmpty ? rawName : "default")
        let key = "\(portType.rawValue)::\(stableSuffix)"

        let displayName: String
        let iconName: String
        switch portType {
        case .headphones, .lineOut:
            displayName = rawName.isEmpty ? "Wired Headphones" : rawName
            iconName = "headphones"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            displayName = rawName.isEmpty ? "Bluetooth Audio" : rawName
            iconName = "headphones"
        case .airPlay:
            displayName = rawName.isEmpty ? "AirPlay" : rawName
            iconName = "airplayaudio"
        case .carAudio:
            displayName = rawName.isEmpty ? "Car Audio" : rawName
            iconName = "car.fill"
        case .usbAudio:
            displayName = rawName.isEmpty ? "USB Audio" : rawName
            iconName = "cable.connector"
        default:
            displayName = rawName.isEmpty ? "Audio Output" : rawName
            iconName = "speaker.wave.2.fill"
        }
        return AudioOutputDescriptor(
            key: key,
            displayName: displayName,
            iconName: iconName,
            isBuiltInSpeaker: false
        )
    }

    func syncEQProfileForCurrentRoute(applyToEngine: Bool = true) {
        guard let lib = library else { return }
        let descriptor = Self.currentOutputDescriptor()
        let changed = lib.switchActiveAudioDevice(descriptor)
        if applyToEngine {
            applyDSPSettings()
        }
        if changed {
            AppLogger.shared.log(.info, "Audio output -> \(descriptor.displayName) [EQ: \(lib.eqPreset.rawValue)]")
        }
    }

    private var audioSessionConfigured = false

    private func configureAudioSession(force: Bool = false) {
        guard force || !audioSessionConfigured else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            audioSessionConfigured = true
        } catch {
            AppLogger.shared.log(.warn, "AVAudioSession error: \(error.localizedDescription)")
        }
    }

    private func configureEngineNodes() {
        guard !engineNodesAttached else { return }
        engine.attach(playerNodeA)
        engine.attach(playerNodeB)
        engine.attach(crossfadeMixer)
        engine.attach(varispeed)
        engine.attach(reverb)
        engine.attach(eq)
        engine.attach(dynamicsLimiter)
        configureDynamicsLimiter()
        dynamicsLimiter.bypass = true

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

    private func configureDynamicsLimiter() {
        let au = dynamicsLimiter.audioUnit
        let scope = AudioUnitScope(kAudioUnitScope_Global)
        // Studio soft-knee Dolby/JamesDSP-style output limiter (Apple DynamicsProcessor param IDs 0,1,2,4,5,6)
        _ = AudioUnitSetParameter(au, AudioUnitParameterID(0), scope, 0, -5.5, 0)   // Threshold (dB)
        _ = AudioUnitSetParameter(au, AudioUnitParameterID(1), scope, 0, 5.5, 0)    // HeadRoom (dB)
        _ = AudioUnitSetParameter(au, AudioUnitParameterID(2), scope, 0, 1.0, 0)    // ExpansionRatio
        _ = AudioUnitSetParameter(au, AudioUnitParameterID(4), scope, 0, 0.002, 0)  // AttackTime (s)
        _ = AudioUnitSetParameter(au, AudioUnitParameterID(5), scope, 0, 0.085, 0)  // ReleaseTime (s)
        _ = AudioUnitSetParameter(au, AudioUnitParameterID(6), scope, 0, 1.0, 0)    // OverallGain / MasterGain (dB)
    }

    func applyDSPSettings() {
        guard let lib = library else { return }
        let gains = lib.eqBandGains
        let bassExtra = Float(lib.bassBoostAmount) // 0...8 dB

        var maxBoost: Float = 0
        for i in 0..<min(10, gains.count) {
            var g = gains[i]
            if i == 0 { g += bassExtra }
            else if i == 1 { g += bassExtra * 0.72 }
            else if i == 2 { g += bassExtra * 0.35 }
            let clamped = max(-12, min(12, g))
            eq.bands[i].gain = clamped
            if clamped > maxBoost { maxBoost = clamped }
        }

        // Dolby / JamesDSP Smart Auto-Preamp + Dynamics Limiter (user-controlled, default OFF):
        if lib.dolbyLimiterEnabled {
            eq.globalGain = maxBoost > 0.5 ? (-maxBoost * 0.78) : 0
            dynamicsLimiter.bypass = false
        } else {
            eq.globalGain = 0
            dynamicsLimiter.bypass = true
        }

        // Separate Slowed (Speed/Pitch) & Hall Reverb controls
        varispeed.rate = lib.slowedEnabled ? Float(max(0.65, min(1.25, lib.playbackSpeed))) : 1.0
        reverb.wetDryMix = lib.reverbEnabled ? Float(max(0, min(80, lib.reverbAmount))) : 0

        let anyDSPActive = lib.dolbyLimiterEnabled
            || lib.eqPreset != .flat
            || lib.eqBandGains.contains { abs($0) > 0.1 }
            || lib.bassBoostAmount > 0.1
            || lib.slowedEnabled
            || lib.reverbEnabled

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
            if let cached = YouTubeMusicService.shared.cachedTempM4AIfExists(trackID: track.id, preferMaxQuality: library?.preferMaxQuality ?? true) {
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
        if let logObs = accessLogObserver {
            NotificationCenter.default.removeObserver(logObs)
            accessLogObserver = nil
        }
        qualityInspectTask?.cancel()
        qualityInspectTask = nil
        pendingAVPlayerSeek = nil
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
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                if type == .began {
                    let wasActivelyPlaying = self.isPlaying && !self.isUserPaused
                    self.shouldResumeAfterInterruption = (self.isPlaying || self.shouldResumeAfterInterruption) && !self.isUserPaused
                    if wasActivelyPlaying {
                        self.savePlaybackState(immediate: true)
                        self.pauseForSystemInterruption()
                    }
                } else if type == .ended {
                    let canResume = self.shouldResumeAfterInterruption && !self.isUserPaused
                    self.shouldResumeAfterInterruption = false
                    if canResume && AVAudioSession.InterruptionOptions(rawValue: optVal).contains(.shouldResume) {
                        self.configureAudioSession(force: true)
                        self.resume()
                    }
                }
            }
        }
    }

    private func observeAudioRouteChanges() {
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = reasonRaw.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if reason == .oldDeviceUnavailable {
                    // AirPods / headphones disconnected: pause and treat as user-paused (never auto-resume on reconnect)
                    self.pause()
                }
                self.syncEQProfileForCurrentRoute(applyToEngine: true)
                self.savePlaybackState(immediate: true)
            }
        }

        // Apple AVAudioEngine contract: hardware sample-rate/channel changes stop the engine
        // and post AVAudioEngineConfigurationChange while keeping nodes attached & connected.
        // Reinstall the mainMixerNode tap for the new hardware format and restart ONLY if playing.
        engineConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEngineConfigurationChange()
            }
        }
    }

    private func observeAppLifecycleForPersistence() {
        appBackgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppInForeground = false
                self.syncVisualizerLifecycle(immediateTapRemoval: true)
                self.savePlaybackState(immediate: true, syncDisk: true)
            }
        }
        appForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppInForeground = true
                self.syncVisualizerLifecycle(immediateTapRemoval: false)
            }
        }
        appTerminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.savePlaybackState(immediate: true, syncDisk: true)
            }
        }
    }

    func setVisualizerVisible(_ visible: Bool, ownerID: UUID? = nil) {
        if visible {
            activeVisualizerOwnerID = ownerID
            let changed = !isVisualizerVisible
            isVisualizerVisible = true
            if changed {
                syncVisualizerLifecycle(immediateTapRemoval: false)
            }
            ensureVisualizerRunningIfVisible()
        } else {
            if let ownerID, let active = activeVisualizerOwnerID, active != ownerID {
                return
            }
            activeVisualizerOwnerID = nil
            guard isVisualizerVisible else { return }
            isVisualizerVisible = false
            syncVisualizerLifecycle(immediateTapRemoval: false)
        }
    }

    private func ensureVisualizerRunningIfVisible() {
        visualizer.setPlaybackActive(isPlaying)
        if isVisualizerEffectivelyActive && isUsingEngine && !tapInstalled {
            reinstallEngineVisualizerTap()
        }
    }

    func setDismissDragging(_ dragging: Bool) {
        guard isDismissDragging != dragging else { return }
        isDismissDragging = dragging
        visualizer.setInteractionPaused(dragging)
        if !dragging && isVisualizerEffectivelyActive && isUsingEngine && !tapInstalled {
            reinstallEngineVisualizerTap()
        }
    }

    private func syncVisualizerLifecycle(immediateTapRemoval: Bool) {
        let visibleNow = isVisualizerVisible && isAppInForeground
        visualizer.setVisibleActive(visibleNow)

        if visibleNow {
            tapRemovalTask?.cancel()
            tapRemovalTask = nil
            if isUsingEngine && !tapInstalled {
                reinstallEngineVisualizerTap()
            }
        } else {
            if immediateTapRemoval {
                removeEngineVisualizerTap()
            } else if tapInstalled {
                // fftGate.isActive is already false (zero audio-thread/FFT work at t=0ms);
                // defer AVAudioNode.removeTap past the dismiss/mode animation so it never hitches.
                tapRemovalTask?.cancel()
                tapRemovalTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    guard !Task.isCancelled, let self else { return }
                    if !(self.isVisualizerVisible && self.isAppInForeground) {
                        self.removeEngineVisualizerTap()
                    }
                }
            }
        }
    }

    private func removeEngineVisualizerTap() {
        tapRemovalTask?.cancel()
        tapRemovalTask = nil
        if tapInstalled {
            engine.mainMixerNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engineFFT = nil
    }

    private func reinstallEngineVisualizerTap() {
        removeEngineVisualizerTap()
        guard isVisualizerVisible && isAppInForeground else { return }
        let mixerFormat = engine.mainMixerNode.outputFormat(forBus: 0)
        guard mixerFormat.sampleRate > 0 && mixerFormat.channelCount > 0 else { return }
        let fft = RealTimeFFTProcessor(gate: visualizer.fftGate, frameRing: visualizer.frameRing)
        self.engineFFT = fft
        let sr = mixerFormat.sampleRate
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: mixerFormat) { [weak self] buffer, _ in
            self?.processAudioMeterBuffer(buffer, fft: fft, sampleRate: sr)
        }
        tapInstalled = true
    }

    private func handleEngineConfigurationChange() {
        guard isUsingEngine else { return }
        reinstallEngineVisualizerTap()
        guard isPlaying && !isUserPaused else { return }
        do {
            engine.prepare()
            try engine.start()
            if !playerNode.isPlaying, let file = audioFile {
                let sr = file.processingFormat.sampleRate
                let targetFrame = AVAudioFramePosition(max(0, currentTime) * sr)
                let clampedFrame = max(0, min(targetFrame, max(0, file.length - 1024)))
                let remaining = AVAudioFrameCount(max(1, file.length - clampedFrame))
                scheduleToken += 1
                let token = scheduleToken
                seekFrameOffset = clampedFrame
                playerNode.stop()
                playerNode.scheduleSegment(file, startingFrame: clampedFrame, frameCount: remaining, at: nil) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.scheduleToken == token, self.isUsingEngine, self.isPlaying else { return }
                        self.handleTrackEnded()
                    }
                }
                playerNode.play()
            }
            AppLogger.shared.log(.stream, "AVAudioEngine restarted after hardware format change")
        } catch {
            AppLogger.shared.log(.warn, "AVAudioEngine config-change restart failed: \(error.localizedDescription)")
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
        let willExpandRadio = contextQueue == nil || (contextQueue?.count ?? 0) <= 1
        radioTrackIDs.removeAll()
        isRadioMixActive = false
        startPlayback(of: track, expandRadioIfNeeded: willExpandRadio)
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
        radioTrackIDs.remove(queue[index].id)
        currentIndex = index
        startPlayback(of: queue[index], expandRadioIfNeeded: false)
    }

    func removeFromQueue(at offsets: IndexSet) {
        queue.remove(atOffsets: offsets)
        if currentIndex >= queue.count {
            currentIndex = max(0, queue.count - 1)
        }
        if isRadioMixActive && !hasUpcomingRadioTracks {
            isRadioMixActive = false
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        isUserPaused = true
        shouldResumeAfterInterruption = false
        performPauseActions()
    }

    private func pauseForSystemInterruption() {
        // System interruption pause: preserves isUserPaused == false & shouldResumeAfterInterruption == true
        // so .ended with .shouldResume can resume ONLY if the user did not manually pause.
        performPauseActions()
    }

    private func performPauseActions() {
        stopCrossfadeOverlay(restoreIncomingVolume: true)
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
        savePlaybackState(immediate: true)
    }

    func resume() {
        isUserPaused = false
        shouldResumeAfterInterruption = false
        // Lazy-start a track that was restored in paused state on app launch
        if let pendingID = pendingRestoreTrackID,
           let track = currentTrack,
           track.id == pendingID,
           !isUsingEngine,
           fallbackPlayer == nil,
           !isUsingWebKit {
            pendingRestoreTrackID = nil
            startPlayback(of: track, expandRadioIfNeeded: false, initialSeekTime: currentTime, autoPlay: true)
            return
        }

        configureAudioSession(force: true)
        if isVideoMode {
            videoPlayer?.play()
            isPlaying = true
        } else if isUsingWebKit {
            WebKitAudioEngine.shared.play()
            isPlaying = true
        } else if isUsingEngine {
            if !engine.isRunning {
                reinstallEngineVisualizerTap()
                do {
                    engine.prepare()
                    try engine.start()
                } catch {
                    AppLogger.shared.log(.warn, "Engine start failed on resume: \(error.localizedDescription)")
                    isPlaying = false
                    updateNowPlayingInfo()
                    return
                }
            }
            playerNode.play()
            isPlaying = engine.isRunning
        } else if let avp = fallbackPlayer {
            avp.play()
            isPlaying = true
        } else if let track = currentTrack {
            startPlayback(of: track, expandRadioIfNeeded: false, initialSeekTime: currentTime, autoPlay: true)
            return
        }
        ensureVisualizerRunningIfVisible()
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
        savePlaybackState(immediate: true)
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
                if !engine.isRunning {
                    configureAudioSession(force: true)
                    try? engine.start()
                }
                playerNode.play()
            }
        } else {
            pendingAVPlayerSeek = nil
            let cm = CMTime(seconds: clamped, preferredTimescale: 600)
            fallbackPlayer?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        currentTime = clamped
        if isPlaying {
            ensureVisualizerRunningIfVisible()
        }
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
        savePlaybackState(immediate: true)
    }

    private func handleTrackEnded() {
        if sleepTimerOption == .endOfTrack {
            sleepTimerOption = .off
            pause()
            return
        }
        nextTrack(forceAutoPlay: true)
    }

    func nextTrack(forceAutoPlay: Bool = false) {
        guard !queue.isEmpty else { return }
        let shouldAutoPlay = forceAutoPlay || isPlaying
        shouldResumeAfterInterruption = false
        if !shouldAutoPlay {
            isUserPaused = true
        }
        if repeatMode == .one {
            seek(to: 0)
            if shouldAutoPlay {
                resume()
            }
            return
        }

        if isShuffleEnabled && queue.count > 1 {
            var nextIdx = Int.random(in: 0..<queue.count)
            if nextIdx == currentIndex {
                nextIdx = (currentIndex + 1) % queue.count
            }
            currentIndex = nextIdx
            startPlayback(of: queue[currentIndex], expandRadioIfNeeded: false, autoPlay: shouldAutoPlay)
            return
        }

        // Playback-boundary defence in depth: skip any radio-sourced AI-slop tracks before they become audible
        if library?.filterAICovers == true {
            var skippedCount = 0
            while currentIndex + 1 < queue.count && skippedCount < 12 {
                let candidate = queue[currentIndex + 1]
                if radioTrackIDs.contains(candidate.id) {
                    let assessment = AISlopDetector.shared.evaluate(track: candidate)
                    if assessment.shouldSkip {
                        AppLogger.shared.log(.info, "Skipped AI radio track at playback boundary '\(candidate.title)' by \(candidate.artist) — \(assessment.summaryLine)")
                        queue.remove(at: currentIndex + 1)
                        radioTrackIDs.remove(candidate.id)
                        skippedCount += 1
                        continue
                    }
                }
                break
            }
        }

        if currentIndex + 1 < queue.count {
            radioTopUpAttempts = 0
            currentIndex += 1
            startPlayback(of: queue[currentIndex], expandRadioIfNeeded: false, autoPlay: shouldAutoPlay)
            if library?.filterAICovers == true && isRadioMixActive {
                topUpRadioQueueIfNeeded()
            }
        } else if repeatMode == .all {
            currentIndex = 0
            startPlayback(of: queue[0], expandRadioIfNeeded: false, autoPlay: shouldAutoPlay)
        } else if (isRadioMixActive || (library?.autoplayEnabled ?? true)), let cur = currentTrack {
            guard radioTopUpAttempts < 2 else {
                radioTopUpAttempts = 0
                radioTrackIDs.removeAll()
                isRadioMixActive = false
                showTransientNotice("Skipped AI tracks — no eligible radio songs found")
                pause()
                clearPersistedPlaybackState()
                return
            }
            radioTopUpAttempts += 1
            let seedID = cur.id
            Task {
                let radio = await YouTubeMusicService.shared.fetchRadioQueue(
                    seedVideoID: seedID,
                    filterAI: library?.filterAICovers ?? true,
                    allowVideosAsAudio: library?.allowYouTubeVideosAsAudio ?? true
                )
                guard self.currentTrack?.id == seedID else { return }
                let existing = Set(self.queue.map(\.id))
                let fresh = radio.filter { !existing.contains($0.id) }
                if !fresh.isEmpty {
                    self.radioTopUpAttempts = 0
                    self.queue.append(contentsOf: fresh)
                    self.radioTrackIDs.formUnion(fresh.map(\.id))
                    self.isRadioMixActive = true
                    self.currentIndex += 1
                    self.startPlayback(of: self.queue[self.currentIndex], expandRadioIfNeeded: false, autoPlay: shouldAutoPlay)
                    self.enrichUpcomingRadioQueue()
                } else {
                    self.radioTopUpAttempts = 0
                    self.radioTrackIDs.removeAll()
                    self.isRadioMixActive = false
                    if self.library?.filterAICovers == true {
                        self.showTransientNotice("Skipped AI tracks — no eligible radio songs found")
                    }
                    self.pause()
                    self.clearPersistedPlaybackState()
                }
            }
        } else {
            pause()
            clearPersistedPlaybackState()
        }
    }

    func previousTrack() {
        let shouldAutoPlay = isPlaying
        shouldResumeAfterInterruption = false
        if !shouldAutoPlay {
            isUserPaused = true
        }
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard !queue.isEmpty else { return }
        if currentIndex > 0 {
            currentIndex -= 1
            startPlayback(of: queue[currentIndex], expandRadioIfNeeded: false, autoPlay: shouldAutoPlay)
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            startPlayback(of: queue[currentIndex], expandRadioIfNeeded: false, autoPlay: shouldAutoPlay)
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
        savePlaybackState(immediate: true)
    }

    func startRadioMix() {
        guard let cur = currentTrack, !isLoadingRadioMix else { return }

        // If Radio Mix is genuinely active with real upcoming radio tracks, tapping toggles it OFF cleanly
        if isRadioMixActive && hasUpcomingRadioTracks {
            let keepPrefix = Array(queue.prefix(min(currentIndex + 1, queue.count)))
            let remainingNonRadio = currentIndex + 1 < queue.count
                ? queue[(currentIndex + 1)...].filter { !radioTrackIDs.contains($0.id) }
                : []
            queue = keepPrefix + remainingNonRadio
            radioTrackIDs.removeAll()
            isRadioMixActive = false
            precacheNextTrack()
            savePlaybackState(immediate: true)
            AppLogger.shared.log(.info, "Radio Mix turned OFF (upcoming radio tracks cleared)")
            return
        }

        // Otherwise (OFF, or stale ON with no real upcoming radio tracks), fetch & insert a fresh Radio Mix
        isLoadingRadioMix = true
        let seedID = cur.id
        Task {
            let radio = await YouTubeMusicService.shared.fetchRadioQueue(
                seedVideoID: seedID,
                filterAI: library?.filterAICovers ?? true,
                allowVideosAsAudio: library?.allowYouTubeVideosAsAudio ?? true
            )
            self.isLoadingRadioMix = false
            guard self.currentTrack?.id == seedID else { return }
            let existing = Set(self.queue.map(\.id))
            let fresh = radio.filter { !existing.contains($0.id) }
            if !fresh.isEmpty {
                let batch = Array(fresh.prefix(20))
                let insertAt = min(self.currentIndex + 1, self.queue.count)
                self.queue.insert(contentsOf: batch, at: insertAt)
                self.radioTrackIDs.formUnion(batch.map(\.id))
                self.isRadioMixActive = true
                self.precacheNextTrack()
                self.enrichUpcomingRadioQueue()
                self.savePlaybackState(immediate: true)
                AppLogger.shared.log(.info, "Radio Mix queued \(batch.count) tracks after '\(cur.title)'")
            } else {
                self.isRadioMixActive = false
                AppLogger.shared.log(.warn, "Radio Mix returned no fresh tracks for '\(cur.title)' [\(seedID)]")
                self.errorMessage = "Radio Mix unavailable right now"
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    if self?.errorMessage == "Radio Mix unavailable right now" {
                        self?.errorMessage = nil
                    }
                }
            }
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
                self.hasVerifiedAudioTrackBitrate = false
                self.applyResolvedStreamQuality(vStream)
                self.inspectAVPlayerItemQuality(item: item, trackID: track.id, generation: self.playbackGeneration, isHLS: vStream.isHLS)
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
            if isUsingEngine, let localURL = currentLocalAudioURL {
                inspectLocalAudioQuality(url: localURL, trackID: track.id, generation: playbackGeneration)
            } else if let item = fallbackPlayer?.currentItem {
                if let stream = currentResolvedStream {
                    applyResolvedStreamQuality(stream)
                }
                inspectAVPlayerItemQuality(item: item, trackID: track.id, generation: playbackGeneration, isHLS: currentResolvedStream?.isHLS ?? false)
            }
            if resumeAt.isFinite && resumeAt >= 0 {
                seek(to: resumeAt)
            }
            if isPlaying { resume() }
        }
    }

    // MARK: - Live Audio Quality (Truthful Bitrate & Codec)
    private func setAudioQuality(_ info: AudioQualityInfo) {
        guard audioQuality != info else { return }
        audioQuality = info
        qualityBadge = info.displayText
        syncLiveActivity(force: false)
    }

    private func resetAudioQuality() {
        qualityInspectTask?.cancel()
        qualityInspectTask = nil
        hasVerifiedAudioTrackBitrate = false
        setAudioQuality(.unknown)
    }

    private func applyResolvedStreamQuality(_ stream: ResolvedStream) {
        hasVerifiedAudioTrackBitrate = false
        setAudioQuality(AudioQualityInfo(bitrateKbps: stream.bitrateKbps, codec: stream.codec))
    }

    private func inspectLocalAudioQuality(url: URL, trackID: String, generation: Int) {
        qualityInspectTask?.cancel()
        qualityInspectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let asset = AVURLAsset(url: url)
            let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            guard !Task.isCancelled, self.playbackGeneration == generation, self.currentTrack?.id == trackID else { return }

            var kbps: Int?
            var codec: String?
            if let audioTrack = tracks.first {
                if let rate = try? await audioTrack.load(.estimatedDataRate), rate > 0 {
                    kbps = Int((Double(rate) / 1000.0).rounded())
                }
                if let descs = try? await audioTrack.load(.formatDescriptions) {
                    codec = Self.codecName(from: descs)
                }
            }

            if kbps == nil {
                if let durCM = try? await asset.load(.duration) {
                    let durSec = CMTimeGetSeconds(durCM)
                    if durSec.isFinite && durSec > 1.0,
                       let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                       let bytes = (attrs[.size] as? NSNumber)?.doubleValue, bytes > 0 {
                        let calc = Int(((bytes * 8.0) / durSec / 1000.0).rounded())
                        if calc > 0 { kbps = calc }
                    }
                }
            }

            guard !Task.isCancelled, self.playbackGeneration == generation, self.currentTrack?.id == trackID else { return }
            if let kbps {
                self.hasVerifiedAudioTrackBitrate = true
                self.setAudioQuality(AudioQualityInfo(bitrateKbps: kbps, codec: codec ?? self.audioQuality.codec))
            } else if let codec, self.audioQuality.codec == nil {
                self.setAudioQuality(AudioQualityInfo(bitrateKbps: self.audioQuality.bitrateKbps, codec: codec))
            }
        }
    }

    private func inspectAVPlayerItemQuality(item: AVPlayerItem, trackID: String, generation: Int, isHLS: Bool) {
        qualityInspectTask?.cancel()
        qualityInspectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let tracks = (try? await item.asset.loadTracks(withMediaType: .audio)) ?? []
            guard !Task.isCancelled, self.playbackGeneration == generation, self.currentTrack?.id == trackID else { return }

            var kbps: Int?
            var codec: String?
            if let audioTrack = tracks.first {
                if let rate = try? await audioTrack.load(.estimatedDataRate), rate > 0 {
                    kbps = Int((Double(rate) / 1000.0).rounded())
                }
                if let descs = try? await audioTrack.load(.formatDescriptions) {
                    codec = Self.codecName(from: descs)
                }
            }

            guard !Task.isCancelled, self.playbackGeneration == generation, self.currentTrack?.id == trackID else { return }
            if let kbps {
                self.hasVerifiedAudioTrackBitrate = true
                self.setAudioQuality(AudioQualityInfo(bitrateKbps: kbps, codec: codec ?? self.audioQuality.codec))
            } else {
                if let codec, self.audioQuality.codec == nil {
                    self.setAudioQuality(AudioQualityInfo(bitrateKbps: self.audioQuality.bitrateKbps, codec: codec))
                }
                if isHLS || !self.audioQuality.isKnown {
                    self.updateAudioQualityFromAccessLog(item: item)
                }
            }
        }
    }

    private func updateAudioQualityFromAccessLog(item: AVPlayerItem) {
        let isHLS = currentResolvedStream?.isHLS ?? false
        if hasVerifiedAudioTrackBitrate && !isHLS { return }
        guard let event = item.accessLog()?.events.last else { return }
        let rawRate = event.indicatedAverageBitrate > 0 ? event.indicatedAverageBitrate : event.indicatedBitrate
        guard rawRate.isFinite && rawRate > 0 else { return }
        let kbps = Int((rawRate / 1000.0).rounded())
        guard kbps > 0 else { return }
        setAudioQuality(AudioQualityInfo(bitrateKbps: kbps, codec: audioQuality.codec))
    }

    private nonisolated static func codecName(from formatDescriptions: [CMFormatDescription]) -> String? {
        for desc in formatDescriptions {
            let subType = CMFormatDescriptionGetMediaSubType(desc)
            switch subType {
            case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
                return "AAC"
            case kAudioFormatOpus:
                return "Opus"
            case kAudioFormatAppleLossless:
                return "ALAC"
            case kAudioFormatFLAC:
                return "FLAC"
            case kAudioFormatMPEGLayer3:
                return "MP3"
            case kAudioFormatLinearPCM:
                return "PCM"
            default:
                continue
            }
        }
        return nil
    }

    // MARK: - Track Metadata Commit (called immediately on normal start, or at exact crossfade handoff)
    private func commitTrackMetadata(_ track: Track, initialTime: TimeInterval = 0) {
        currentTrack = track
        isVideoMode = false
        isLoadingVideo = false
        errorMessage = nil
        resetAudioQuality()
        currentTime = max(0, initialTime)
        duration = track.durationSeconds
        syncedLyrics = []
        plainLyrics = nil
        lyricsSource = nil
        lyricSyncOffset = 0.0
        sponsorSegments = []
        sponsorSkipNotice = nil
        skippedSegmentIDs = []
        autoCrossfadeTriggeredTrackID = nil
        library?.recordPlayed(track)
        loadLockScreenArtworkAndPalette(for: track)
        updateNowPlayingInfo()
        AppLogger.shared.log(.info, "Playing '\(track.title)' by \(track.artist) [\(track.id)]")

        // Parallel Multi-Source Lyrics fetch (with videoID for native YT Music fallback)
        isLoadingLyrics = true
        Task {
            let result = await LyricsService.shared.fetchLyrics(
                title: track.title,
                artist: track.artist,
                duration: track.durationSeconds,
                videoID: track.id
            )
            if self.currentTrack?.id == track.id {
                self.syncedLyrics = result.synced
                self.plainLyrics = result.plain
                self.lyricsSource = result.source
                self.isLoadingLyrics = false
            }
        }

        // Parallel live YT Music Like / Dislike status check so thumbs up/down always reflects real account state
        if YouTubeAuthManager.shared.isSignedIn {
            Task {
                if let rating = await YouTubeMusicService.shared.fetchTrackRating(videoID: track.id) {
                    if self.currentTrack?.id == track.id {
                        self.library?.applyRemoteRating(track, rating: rating)
                    }
                }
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

        pendingRestoreTrackID = nil
        savePlaybackState(immediate: true)
    }

    // MARK: - Live AI Filter Toggle & Background Radio Queue Enrichment
    func handleFilterAICoversChanged(enabled: Bool) {
        guard enabled else {
            radioAIEnrichTask?.cancel()
            radioAIEnrichTask = nil
            return
        }
        purgeFlaggedUpcomingRadioTracks(advanceIfCurrentFlagged: true)
        enrichUpcomingRadioQueue()
    }

    private func showTransientNotice(_ message: String) {
        errorMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if self?.errorMessage == message {
                self?.errorMessage = nil
            }
        }
    }

    private func purgeFlaggedUpcomingRadioTracks(advanceIfCurrentFlagged: Bool) {
        guard library?.filterAICovers == true else { return }
        var removedCount = 0
        if currentIndex + 1 < queue.count {
            var idx = queue.count - 1
            while idx > currentIndex {
                let t = queue[idx]
                if radioTrackIDs.contains(t.id) {
                    let assessment = AISlopDetector.shared.evaluate(track: t)
                    if assessment.shouldSkip {
                        AppLogger.shared.log(.info, "Purged AI radio track from queue '\(t.title)' by \(t.artist) — \(assessment.summaryLine)")
                        queue.remove(at: idx)
                        radioTrackIDs.remove(t.id)
                        removedCount += 1
                    }
                }
                idx -= 1
            }
        }
        if removedCount > 0 {
            if isRadioMixActive && !hasUpcomingRadioTracks {
                topUpRadioQueueIfNeeded()
            }
            precacheNextTrack()
            savePlaybackState(immediate: true)
        }
        if advanceIfCurrentFlagged,
           let cur = currentTrack,
           radioTrackIDs.contains(cur.id) {
            let assessment = AISlopDetector.shared.evaluate(track: cur)
            if assessment.shouldSkip {
                AppLogger.shared.log(.info, "Current radio track flagged as AI ('\(cur.title)' — \(assessment.summaryLine)); advancing smoothly")
                radioTrackIDs.remove(cur.id)
                nextTrack()
            }
        }
    }

    private func topUpRadioQueueIfNeeded() {
        guard isRadioMixActive, let cur = currentTrack else { return }
        let upcomingRadioCount = currentIndex + 1 < queue.count
            ? queue[(currentIndex + 1)...].filter { radioTrackIDs.contains($0.id) }.count
            : 0
        guard upcomingRadioCount < 3 else { return }
        let seedID = cur.id
        Task {
            await self.appendRadioTracks(seedID: seedID)
        }
    }

    private func enrichUpcomingRadioQueue() {
        guard library?.filterAICovers == true else { return }
        radioAIEnrichTask?.cancel()
        let upcoming: [Track]
        if currentIndex + 1 < queue.count {
            upcoming = Array(queue[(currentIndex + 1)...].filter { radioTrackIDs.contains($0.id) }.prefix(6))
        } else {
            upcoming = []
        }
        guard !upcoming.isEmpty else { return }

        radioAIEnrichTask = Task { @MainActor [weak self] in
            for t in upcoming {
                if Task.isCancelled { return }
                let enrichment = await YouTubeMusicService.shared.enrichTrackForAIFilter(track: t)
                if Task.isCancelled { return }
                if enrichment != nil {
                    self?.purgeFlaggedUpcomingRadioTracks(advanceIfCurrentFlagged: false)
                }
            }
        }
    }

    // MARK: - Core Playback Start (Zero-Interruption Resolve + True Overlapping Crossfade)
    private func startPlayback(of track: Track, expandRadioIfNeeded: Bool, initialSeekTime: TimeInterval = 0, autoPlay: Bool = true) {
        shouldResumeAfterInterruption = false
        isUserPaused = !autoPlay
        // Final playback-boundary guard for radio-sourced tracks (never blocks explicit manual plays)
        if library?.filterAICovers == true && radioTrackIDs.contains(track.id) {
            let assessment = AISlopDetector.shared.evaluate(track: track)
            if assessment.shouldSkip {
                AppLogger.shared.log(.info, "Blocked AI radio track at startPlayback '\(track.title)' by \(track.artist) — \(assessment.summaryLine)")
                if queue.indices.contains(currentIndex) && queue[currentIndex].id == track.id {
                    queue.remove(at: currentIndex)
                    currentIndex = max(0, currentIndex - 1)
                }
                radioTrackIDs.remove(track.id)
                nextTrack()
                return
            }
        }
        loadTask?.cancel()
        playbackGeneration += 1
        let gen = playbackGeneration

        let cf = library?.crossfadeSeconds ?? 3.0
        let isRapidSkipping = (crossfadeTask != nil) || isLoadingStream
        let hasActiveAudio = isPlaying && !isVideoMode && !isUsingWebKit && (
            fallbackPlayer != nil || (isUsingEngine && currentLocalAudioURL != nil)
        )
        let shouldCrossfade = cf > 0.1 && hasActiveAudio && !isRapidSkipping && currentTrack?.id != track.id

        if shouldCrossfade {
            // Keep currently playing song at 100% full volume with ZERO interruption
            // until the new/searched track is resolved and actually ready to play!
            isLoadingStream = true
            errorMessage = nil
            AppLogger.shared.log(.stream, "Resolving '\(track.title)' in background while current track keeps playing (crossfade \(Int(cf))s)")
        } else {
            cleanupAllPlayers()
            commitTrackMetadata(track, initialTime: initialSeekTime)
            isLoadingStream = true
        }

        loadTask = Task {
            configureAudioSession(force: initialSeekTime > 0 || !audioSessionConfigured)


            let hasCustomEQ = (library?.eqBandGains ?? []).contains { abs($0) > 0.1 }
            let needsEngine = (library?.dolbyLimiterEnabled ?? false)
                || (library?.eqPreset ?? .flat) != .flat
                || hasCustomEQ
                || (library?.bassBoostAmount ?? 0) > 0.1
                || (library?.slowedEnabled ?? false) || (library?.reverbEnabled ?? false)

            // 1. Offline downloaded file check
            if let lib = library, lib.isDownloaded(track.id) {
                let localURL = lib.localAudioURL(for: track.id)
                if FileManager.default.fileExists(atPath: localURL.path) {
                    guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                    await self.startLocalFilePlayback(
                        url: localURL,
                        track: track,
                        gen: gen,
                        needsEngine: needsEngine,
                        shouldCrossfade: shouldCrossfade,
                        crossfadeDuration: cf,
                        startTime: initialSeekTime,
                        autoPlay: autoPlay,
                        expandRadioIfNeeded: expandRadioIfNeeded,
                        resolvedStream: nil,
                        logLabel: "offline file"
                    )
                    return
                }
            }

            // 2. Instant pre-cached temp M4A check (0.0s start!)
            if let cached = YouTubeMusicService.shared.cachedTempM4AIfExists(trackID: track.id, preferMaxQuality: library?.preferMaxQuality ?? true) {
                guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                await self.startLocalFilePlayback(
                    url: cached,
                    track: track,
                    gen: gen,
                    needsEngine: needsEngine,
                    shouldCrossfade: shouldCrossfade,
                    crossfadeDuration: cf,
                    startTime: initialSeekTime,
                    autoPlay: autoPlay,
                    expandRadioIfNeeded: expandRadioIfNeeded,
                    resolvedStream: nil,
                    logLabel: "pre-cached M4A"
                )
                return
            }

            // 3. Try JioSaavn (320 -> 160 -> 96 -> 64 verified descending) first when Max Quality is enabled, with seamless Vektor YouTube InnerTube fallback
            let maxQ = library?.preferMaxQuality ?? true
            var candidates: [ResolvedStream] = []
            if maxQ {
                candidates = await JioSaavnService.shared.resolveStreams(
                    title: track.title,
                    artist: track.artist,
                    expectedDuration: track.durationSeconds
                )
            }
            if candidates.isEmpty {
                candidates = await YouTubeMusicService.shared.resolveAudioStreams(videoID: track.id, preferMaxQuality: maxQ)
            }
            guard !candidates.isEmpty else {
                if !Task.isCancelled, self.playbackGeneration == gen { self.handleResolveFailure(for: track, wasCrossfade: shouldCrossfade) }
                return
            }
            guard !Task.isCancelled, self.playbackGeneration == gen else { return }

            // Fastest path: instant native AVPlayer streaming (<0.4s start) with true dual-AVPlayer overlapping crossfade when no DSP/limiter is active!
            if !needsEngine {
                if shouldCrossfade {
                    for (idx, cand) in candidates.enumerated() {
                        guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                        if let (readyPlayer, readyItem) = await self.prepareReadyAVPlayer(url: cand.url, headers: cand.headers) {
                            guard !Task.isCancelled, self.playbackGeneration == gen else {
                                readyPlayer.pause()
                                return
                            }
                            let rest = Array(candidates.dropFirst(idx + 1))
                            self.currentResolvedStream = cand
                            let outgoing = await self.detachActivePlayerForCrossfade()
                            self.commitTrackMetadata(track)
                            self.applyResolvedStreamQuality(cand)
                            AppLogger.shared.log(.stream, "Crossfade handoff [\(cand.sourceName)] -> \(cand.bitrateLabel)")
                            self.attachPreparedAVPlayer(readyPlayer, item: readyItem, track: track, remainingCandidates: rest, initialVolume: outgoing != nil ? 0.0 : 1.0)
                            if let out = outgoing {
                                self.runEqualPowerCrossfade(outgoing: out, incomingAVPlayer: readyPlayer, incomingUsesEngine: false, duration: cf)
                            }
                            self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                            return
                        }
                    }
                    if !Task.isCancelled, self.playbackGeneration == gen { self.handleResolveFailure(for: track, wasCrossfade: shouldCrossfade) }
                    return
                } else if let first = candidates.first {
                    let rest = Array(candidates.dropFirst())
                    self.currentResolvedStream = first
                    self.applyResolvedStreamQuality(first)
                    AppLogger.shared.log(.stream, "Instant native stream [\(first.sourceName)] -> \(first.bitrateLabel)")
                    self.beginFallbackAVPlayer(url: first.url, headers: first.headers, track: track, remainingCandidates: rest, startTime: initialSeekTime, autoPlay: autoPlay)
                    self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                    return
                }
            }

            // DSP path (Dolby Limiter / 10-Band EQ / Bass Boost / Slowed / Reverb): download verified M4A to temp cache while old track keeps playing
            let m4aList = candidates.filter { !$0.isHLS }
            for cand in m4aList {
                guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                if let localFile = await YouTubeMusicService.shared.downloadToTempM4A(stream: cand, trackID: track.id) {
                    guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                    self.currentResolvedStream = cand
                    await self.startLocalFilePlayback(
                        url: localFile,
                        track: track,
                        gen: gen,
                        needsEngine: true,
                        shouldCrossfade: shouldCrossfade,
                        crossfadeDuration: cf,
                        startTime: initialSeekTime,
                        autoPlay: autoPlay,
                        expandRadioIfNeeded: expandRadioIfNeeded,
                        resolvedStream: cand,
                        logLabel: "DSP M4A [\(cand.sourceName)]"
                    )
                    return
                }
            }

            // Automatic fallback to instant native AVPlayer streaming if DSP download failed
            if shouldCrossfade {
                for (idx, cand) in candidates.enumerated() {
                    guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                    if let (readyPlayer, readyItem) = await self.prepareReadyAVPlayer(url: cand.url, headers: cand.headers) {
                        guard !Task.isCancelled, self.playbackGeneration == gen else {
                            readyPlayer.pause()
                            return
                        }
                        let rest = Array(candidates.dropFirst(idx + 1))
                        self.currentResolvedStream = cand
                        let outgoing = await self.detachActivePlayerForCrossfade()
                        self.commitTrackMetadata(track)
                        self.applyResolvedStreamQuality(cand)
                        self.attachPreparedAVPlayer(readyPlayer, item: readyItem, track: track, remainingCandidates: rest, initialVolume: outgoing != nil ? 0.0 : 1.0)
                        if let out = outgoing {
                            self.runEqualPowerCrossfade(outgoing: out, incomingAVPlayer: readyPlayer, incomingUsesEngine: false, duration: cf)
                        }
                        self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                        return
                    }
                }
                if !Task.isCancelled, self.playbackGeneration == gen { self.handleResolveFailure(for: track, wasCrossfade: shouldCrossfade) }
                return
            } else if let first = candidates.first {
                guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                self.currentResolvedStream = first
                self.applyResolvedStreamQuality(first)
                AppLogger.shared.log(.stream, "Fallback instant native stream [\(first.sourceName)] -> \(first.bitrateLabel)")
                self.beginFallbackAVPlayer(url: first.url, headers: first.headers, track: track, remainingCandidates: Array(candidates.dropFirst()), startTime: initialSeekTime, autoPlay: autoPlay)
                self.postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                return
            }

            if !Task.isCancelled, self.playbackGeneration == gen { self.handleResolveFailure(for: track, wasCrossfade: shouldCrossfade) }
        }
    }

    private func handleResolveFailure(for track: Track, wasCrossfade: Bool) {
        self.isLoadingStream = false
        if wasCrossfade {
            AppLogger.shared.log(.warn, "Next track '\(track.title)' unavailable — keeping current song playing")
            self.errorMessage = "Next track unavailable"
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if self?.errorMessage == "Next track unavailable" {
                    self?.errorMessage = nil
                }
            }
        } else {
            self.errorMessage = "Stream unavailable. Tap to retry."
            self.isPlaying = false
        }
    }

    // MARK: - True Overlapping Crossfade Helpers
    private func prepareReadyAVPlayer(url: URL, headers: [String: String]) async -> (AVPlayer, AVPlayerItem)? {
        let item: AVPlayerItem
        if !headers.isEmpty && !url.isFileURL {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        item.preferredForwardBufferDuration = 2.0
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        player.volume = 0.0

        // Poll up to 4.5s for item.status == .readyToPlay while outgoing song plays uninterrupted
        for _ in 0..<90 {
            if Task.isCancelled { return nil }
            switch item.status {
            case .readyToPlay:
                // Brief pre-buffer check (max 400ms) so incoming AVPlayer has audio frames ready on frame 1
                if !url.isFileURL {
                    for _ in 0..<8 {
                        if Task.isCancelled { return nil }
                        if item.isPlaybackLikelyToKeepUp || !item.loadedTimeRanges.isEmpty { break }
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
                return (player, item)
            case .failed:
                return nil
            default:
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        return item.status == .failed ? nil : (player, item)
    }

    private func openAudioFileAsync(url: URL) async -> AVAudioFile? {
        await Task.detached(priority: .userInitiated) {
            try? AVAudioFile(forReading: url)
        }.value
    }

    private func canGaplessCrossfadeOnEngine(format: AVAudioFormat) -> Bool {
        guard isUsingEngine, engine.isRunning, let graphFmt = engineGraphFormat else { return false }
        return abs(graphFmt.sampleRate - format.sampleRate) < 1.0 && graphFmt.channelCount == format.channelCount
    }

    private func startLocalFilePlayback(
        url: URL,
        track: Track,
        gen: Int,
        needsEngine: Bool,
        shouldCrossfade: Bool,
        crossfadeDuration cf: Double,
        startTime: TimeInterval,
        autoPlay: Bool,
        expandRadioIfNeeded: Bool,
        resolvedStream: ResolvedStream?,
        logLabel: String
    ) async {
        // Zero-glitch AVPlayer path when no DSP/EQ is active and engine is not running:
        // avoids cold-starting AVAudioEngine (CoreAudio IO reconfig) while an outgoing AVPlayer is playing!
        if !needsEngine && !isUsingEngine {
            if shouldCrossfade {
                if let (readyPlayer, readyItem) = await prepareReadyAVPlayer(url: url, headers: [:]) {
                    guard !Task.isCancelled, self.playbackGeneration == gen else {
                        readyPlayer.pause()
                        return
                    }
                    let outgoing = await detachActivePlayerForCrossfade()
                    commitTrackMetadata(track)
                    if let stream = resolvedStream { applyResolvedStreamQuality(stream) } else { resetAudioQuality() }
                    AppLogger.shared.log(.stream, "Gapless AVPlayer crossfade (\(logLabel)) for \(track.id)")
                    attachPreparedAVPlayer(readyPlayer, item: readyItem, track: track, remainingCandidates: [], initialVolume: outgoing != nil ? 0.0 : 1.0, startTime: startTime, autoPlay: autoPlay)
                    inspectLocalAudioQuality(url: url, trackID: track.id, generation: gen)
                    if let out = outgoing {
                        runEqualPowerCrossfade(outgoing: out, incomingAVPlayer: readyPlayer, incomingUsesEngine: false, duration: cf)
                    }
                    postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                    return
                }
            } else {
                if let stream = resolvedStream { applyResolvedStreamQuality(stream) } else { resetAudioQuality() }
                AppLogger.shared.log(.stream, "Instant local AVPlayer (\(logLabel)) for \(track.id)")
                beginFallbackAVPlayer(url: url, headers: [:], track: track, remainingCandidates: [], startTime: startTime, autoPlay: autoPlay)
                inspectLocalAudioQuality(url: url, trackID: track.id, generation: gen)
                postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
                return
            }
        }

        // Open AVAudioFile off the main thread before touching the live audio graph
        let preopenedFile = await openAudioFileAsync(url: url)
        guard !Task.isCancelled, self.playbackGeneration == gen else { return }

        // True 0ms gapless dual-playerNode crossfade inside the already-running AVAudioEngine (zero engine.stop!)
        if shouldCrossfade, autoPlay, startTime <= 0.25, let file = preopenedFile, canGaplessCrossfadeOnEngine(format: file.processingFormat) {
            commitTrackMetadata(track)
            if let stream = resolvedStream { applyResolvedStreamQuality(stream) } else { resetAudioQuality() }
            AppLogger.shared.log(.stream, "Gapless dual-node AVAudioEngine crossfade (\(logLabel)) for \(track.id)")
            beginGaplessEngineCrossfade(file: file, url: url, track: track, duration: cf)
            postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
            return
        }

        let outgoing = shouldCrossfade ? await detachActivePlayerForCrossfade() : nil
        if shouldCrossfade { commitTrackMetadata(track) }
        if let stream = resolvedStream { applyResolvedStreamQuality(stream) } else { resetAudioQuality() }
        AppLogger.shared.log(.stream, "Playing \(logLabel) via AVAudioEngine for \(track.id)")
        beginLocalEnginePlayback(url: url, track: track, preopenedFile: preopenedFile, initialVolume: outgoing != nil ? 0.0 : 1.0, startTime: startTime, autoPlay: autoPlay)
        if let out = outgoing {
            runEqualPowerCrossfade(outgoing: out, incomingAVPlayer: nil, incomingUsesEngine: true, duration: cf)
        }
        postStartTasks(track: track, expandRadio: expandRadioIfNeeded)
    }

    private func beginGaplessEngineCrossfade(file: AVAudioFile, url: URL, track: Track, duration cfDuration: Double) {
        // Stop any older lingering fade-out without disturbing the active playing node
        crossfadeTask?.cancel()
        crossfadeTask = nil
        fadingOutPlayer?.pause()
        fadingOutPlayer = nil
        fadingOutEngineNode?.stop()
        fadingOutEngineNode?.volume = 0.0
        fadingOutEngineNode = nil

        let outgoingNode = playerNode
        let incomingNode = inactivePlayerNode
        let startOutVol = outgoingNode.volume > 0.05 ? outgoingNode.volume : 1.0

        activePlayerNodeIndex = (activePlayerNodeIndex == 0) ? 1 : 0
        audioFile = file
        currentLocalAudioURL = url
        duration = Double(file.length) / file.processingFormat.sampleRate
        seekFrameOffset = 0
        currentTime = 0
        isUsingEngine = true
        isLoadingStream = false
        inspectLocalAudioQuality(url: url, trackID: track.id, generation: playbackGeneration)

        scheduleToken += 1
        let token = scheduleToken
        crossfadeTriggeredForToken = -1

        incomingNode.stop()
        incomingNode.volume = 0.0
        incomingNode.scheduleFile(file, at: nil) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.scheduleToken == token, self.isUsingEngine, self.isPlaying else { return }
                self.handleTrackEnded()
            }
        }
        engine.mainMixerNode.outputVolume = 1.0
        incomingNode.play()
        isPlaying = engine.isRunning
        fadingOutEngineNode = outgoingNode

        runEqualPowerEngineCrossfade(outgoingNode: outgoingNode, incomingNode: incomingNode, startOutVol: startOutVol, duration: cfDuration)
        ensureVisualizerRunningIfVisible()
        startEngineProgressTimer()
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    private func runEqualPowerEngineCrossfade(
        outgoingNode: AVAudioPlayerNode,
        incomingNode: AVAudioPlayerNode,
        startOutVol: Float,
        duration: Double
    ) {
        crossfadeTask?.cancel()
        let clampedDuration = max(0.4, min(10.0, duration))
        let steps = max(24, Int(clampedDuration * 30.0))
        let stepNanos = UInt64((clampedDuration / Double(steps)) * 1_000_000_000)

        crossfadeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for step in 1...steps {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: stepNanos)
                if Task.isCancelled { break }
                let t = Double(step) / Double(steps)
                let outVol = startOutVol * Float(cos(t * .pi * 0.5))
                let inVol = Float(sin(t * .pi * 0.5))
                outgoingNode.volume = max(0.0, outVol)
                incomingNode.volume = min(1.0, inVol)
            }
            outgoingNode.volume = 0.0
            outgoingNode.stop()
            if self.fadingOutEngineNode === outgoingNode {
                self.fadingOutEngineNode = nil
            }
            incomingNode.volume = 1.0
            self.crossfadeTask = nil
        }
    }

    private func liveEnginePlaybackTime() -> TimeInterval {
        if isUsingEngine,
           let nodeTime = playerNode.lastRenderTime,
           let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
           let file = audioFile,
           file.processingFormat.sampleRate > 0 {
            let sec = Double(seekFrameOffset + playerTime.sampleTime) / file.processingFormat.sampleRate
            if sec.isFinite && sec >= 0 {
                return min(sec, max(duration, sec))
            }
        }
        return currentTime
    }

    private func detachActivePlayerForCrossfade() async -> AVPlayer? {
        // Cancel any previous overlapping fade-out cleanly
        crossfadeTask?.cancel()
        crossfadeTask = nil
        fadingOutPlayer?.pause()
        fadingOutPlayer = nil

        dspHandoffTask?.cancel()
        scheduleToken += 1
        engineTimer?.invalidate()
        engineTimer = nil

        if let activeAV = fallbackPlayer {
            // Detach observers from outgoing AVPlayer without pausing it!
            statusObserver?.invalidate()
            statusObserver = nil
            if let obs = timeObserver {
                activeAV.removeTimeObserver(obs)
                timeObserver = nil
            }
            if let end = endObserver {
                NotificationCenter.default.removeObserver(end)
                endObserver = nil
            }
            if let logObs = accessLogObserver {
                NotificationCenter.default.removeObserver(logObs)
                accessLogObserver = nil
            }
            qualityInspectTask?.cancel()
            qualityInspectTask = nil
            fallbackPlayer = nil
            fadingOutPlayer = activeAV
            return activeAV
        }

        if isUsingEngine, let oldURL = currentLocalAudioURL {
            // Fallback handoff (only when crossing from AVAudioEngine -> AVPlayer or sample-rate mismatch):
            // Wait for outPlayer readiness, then seek to exact live render sampleTime before releasing playerNode.
            let outItem = AVPlayerItem(url: oldURL)
            let outPlayer = AVPlayer(playerItem: outItem)
            outPlayer.automaticallyWaitsToMinimizeStalling = false
            outPlayer.volume = 0.0
            for _ in 0..<10 {
                if outItem.status == .readyToPlay || outItem.status == .failed { break }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            let exactLiveTime = liveEnginePlaybackTime() + 0.025
            let cm = CMTime(seconds: max(0, exactLiveTime), preferredTimescale: 600)
            await outPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            let targetVol = engine.mainMixerNode.outputVolume * playerNode.volume
            outPlayer.volume = targetVol
            outPlayer.play()
            try? await Task.sleep(nanoseconds: 20_000_000)
            playerNodeA.stop()
            playerNodeB.stop()
            fadingOutEngineNode = nil
            isUsingEngine = false
            audioFile = nil
            fadingOutPlayer = outPlayer
            return outPlayer
        }

        return nil
    }

    private func runEqualPowerCrossfade(
        outgoing: AVPlayer,
        incomingAVPlayer: AVPlayer?,
        incomingUsesEngine: Bool,
        duration: Double
    ) {
        crossfadeTask?.cancel()
        let clampedDuration = max(0.4, min(10.0, duration))
        let startOutVol = outgoing.volume > 0.05 ? outgoing.volume : 1.0
        let steps = max(24, Int(clampedDuration * 25.0))
        let stepNanos = UInt64((clampedDuration / Double(steps)) * 1_000_000_000)

        crossfadeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for step in 1...steps {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: stepNanos)
                if Task.isCancelled { break }
                let t = Double(step) / Double(steps)
                // Equal-power cosine/sine curve keeps total perceived loudness rock-steady!
                let outVol = startOutVol * Float(cos(t * .pi * 0.5))
                let inVol = Float(sin(t * .pi * 0.5))
                outgoing.volume = max(0.0, outVol)
                if incomingUsesEngine {
                    self.engine.mainMixerNode.outputVolume = min(1.0, inVol)
                } else {
                    incomingAVPlayer?.volume = min(1.0, inVol)
                }
            }
            outgoing.volume = 0.0
            outgoing.pause()
            if self.fadingOutPlayer === outgoing {
                self.fadingOutPlayer = nil
            }
            if incomingUsesEngine {
                self.engine.mainMixerNode.outputVolume = 1.0
            } else {
                incomingAVPlayer?.volume = 1.0
            }
            self.crossfadeTask = nil
        }
    }

    private func stopCrossfadeOverlay(restoreIncomingVolume: Bool) {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        fadingOutPlayer?.pause()
        fadingOutPlayer = nil
        fadingOutEngineNode?.stop()
        fadingOutEngineNode?.volume = 0.0
        fadingOutEngineNode = nil
        if restoreIncomingVolume {
            playerNode.volume = 1.0
            engine.mainMixerNode.outputVolume = 1.0
            fallbackPlayer?.volume = 1.0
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
        guard currentIndex + 1 < queue.count else { return }
        let filterAI = library?.filterAICovers == true
        var candidateTrack: Track?
        for idx in (currentIndex + 1)..<queue.count {
            let t = queue[idx]
            if filterAI && radioTrackIDs.contains(t.id) && AISlopDetector.shared.shouldSkip(track: t) {
                continue
            }
            candidateTrack = t
            break
        }
        guard let nextTrack = candidateTrack else { return }
        if library?.isDownloaded(nextTrack.id) == true { return }
        let maxQ = library?.preferMaxQuality ?? true
        precacheTask = Task.detached(priority: .utility) {
            await YouTubeMusicService.shared.precacheTrack(track: nextTrack, preferMaxQuality: maxQ)
        }
    }

    private func appendRadioTracks(seedID: String) async {
        let radio = await YouTubeMusicService.shared.fetchRadioQueue(
            seedVideoID: seedID,
            filterAI: library?.filterAICovers ?? true,
            allowVideosAsAudio: library?.allowYouTubeVideosAsAudio ?? true
        )
        guard currentTrack?.id == seedID else { return }
        let existing = Set(queue.map(\.id))
        let fresh = radio.filter { !existing.contains($0.id) }
        if !fresh.isEmpty {
            let batch = Array(fresh.prefix(15))
            queue.append(contentsOf: batch)
            radioTrackIDs.formUnion(batch.map(\.id))
            isRadioMixActive = true
            enrichUpcomingRadioQueue()
            savePlaybackState(immediate: true)
        }
    }

    // MARK: - AVAudioEngine Local M4A Playback (10-Band EQ + Bass Boost + Slowed/Reverb + Beat Visualizer)
    private func beginLocalEnginePlayback(url: URL, track: Track, preopenedFile: AVAudioFile? = nil, initialVolume: Float = 1.0, startTime: TimeInterval = 0, autoPlay: Bool = true) {
        do {
            let file = try (preopenedFile ?? AVAudioFile(forReading: url))
            let format = file.processingFormat
            guard format.sampleRate > 0 && format.channelCount > 0 else {
                beginFallbackAVPlayer(url: url, track: track, startTime: startTime, autoPlay: autoPlay)
                return
            }

            audioFile = file
            currentLocalAudioURL = url
            duration = Double(file.length) / format.sampleRate
            isUsingEngine = true
            inspectLocalAudioQuality(url: url, trackID: track.id, generation: playbackGeneration)

            if tapInstalled {
                engine.mainMixerNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            playerNodeA.stop()
            playerNodeB.stop()
            fadingOutEngineNode = nil
            engine.stop()

            engine.connect(playerNodeA, to: crossfadeMixer, format: format)
            engine.connect(playerNodeB, to: crossfadeMixer, format: format)
            engine.connect(crossfadeMixer, to: varispeed, format: format)
            engine.connect(varispeed, to: reverb, format: format)
            engine.connect(reverb, to: eq, format: format)
            engine.connect(eq, to: dynamicsLimiter, format: format)
            engine.connect(dynamicsLimiter, to: engine.mainMixerNode, format: format)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
            engineGraphFormat = format
            playerNode.volume = 1.0
            inactivePlayerNode.volume = 0.0

            applyDSPSettings()

            reinstallEngineVisualizerTap()

            engine.prepare()
            try engine.start()

            engine.mainMixerNode.outputVolume = initialVolume

            scheduleToken += 1
            let token = scheduleToken
            crossfadeTriggeredForToken = -1
            if startTime > 0.25 && duration > 1.0 {
                let clampedStart = max(0, min(startTime, max(0, duration - 0.5)))
                let targetFrame = AVAudioFramePosition(clampedStart * format.sampleRate)
                let clampedFrame = max(0, min(targetFrame, max(0, file.length - 1024)))
                let remaining = AVAudioFrameCount(max(1, file.length - clampedFrame))
                seekFrameOffset = clampedFrame
                currentTime = clampedStart
                playerNode.scheduleSegment(file, startingFrame: clampedFrame, frameCount: remaining, at: nil) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.scheduleToken == token, self.isUsingEngine, self.isPlaying else { return }
                        self.handleTrackEnded()
                    }
                }
            } else {
                seekFrameOffset = 0
                playerNode.scheduleFile(file, at: nil) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.scheduleToken == token, self.isUsingEngine, self.isPlaying else { return }
                        self.handleTrackEnded()
                    }
                }
            }
            if autoPlay {
                playerNode.play()
                isPlaying = engine.isRunning
            } else {
                isPlaying = false
            }
            isLoadingStream = false
            ensureVisualizerRunningIfVisible()
            startEngineProgressTimer()
            updateNowPlayingInfo()
            syncLiveActivity(force: true)
            AppLogger.shared.log(.stream, "AVAudioEngine active (\(Int(format.sampleRate)) Hz, 10-Band EQ + Visualizer)")
        } catch {
            AppLogger.shared.log(.warn, "AVAudioEngine init fallback: \(error.localizedDescription)")
            beginFallbackAVPlayer(url: url, track: track, startTime: startTime, autoPlay: autoPlay)
        }
    }

    private nonisolated func processAudioMeterBuffer(_ buffer: AVAudioPCMBuffer, fft: RealTimeFFTProcessor, sampleRate: Double) {
        guard let chData = buffer.floatChannelData?[0] else { return }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }
        fft.enqueueSamples(chData, count: frameCount, sampleRate: sampleRate)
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
        if isUsingEngine && crossfadeTask == nil {
            if engine.mainMixerNode.outputVolume < 0.98 {
                engine.mainMixerNode.outputVolume = 1.0
            }
            if playerNode.volume < 0.98 {
                playerNode.volume = 1.0
            }
        }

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

        // True overlapping crossfade trigger near end of track (never fades out early — waits for next track!)
        let cf = library?.crossfadeSeconds ?? 3.0
        if cf > 0.1 && isUsingEngine && !isVideoMode && duration > cf + 5 && repeatMode != .one && sleepTimerOption != .endOfTrack {
            let remaining = duration - currentTime
            if remaining <= cf + 1.2 && remaining > 0.4, let curID = currentTrack?.id, autoCrossfadeTriggeredTrackID != curID {
                autoCrossfadeTriggeredTrackID = curID
                nextTrack()
                return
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
        savePlaybackState(immediate: false)
    }

    // MARK: - Instant Streaming AVPlayer (HLS with HTTP headers + zero-stall instant start + True Overlapping Crossfade)
    private func beginFallbackAVPlayer(url: URL, headers: [String: String] = [:], track: Track, remainingCandidates: [ResolvedStream] = [], startTime: TimeInterval = 0, autoPlay: Bool = true) {
        let item: AVPlayerItem
        if !headers.isEmpty && !url.isFileURL {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        item.preferredForwardBufferDuration = 2.0
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = false
        attachPreparedAVPlayer(avPlayer, item: item, track: track, remainingCandidates: remainingCandidates, initialVolume: 1.0, startTime: startTime, autoPlay: autoPlay)
    }

    private func attachPreparedAVPlayer(
        _ avPlayer: AVPlayer,
        item: AVPlayerItem,
        track: Track,
        remainingCandidates: [ResolvedStream],
        initialVolume: Float,
        startTime: TimeInterval = 0,
        autoPlay: Bool = true
    ) {
        isUsingEngine = false
        avPlayer.volume = initialVolume
        AVPlayerSpectrumTap.attach(to: item, gate: visualizer.fftGate, frameRing: visualizer.frameRing)

        self.pendingAVPlayerSeek = startTime > 0.25 ? startTime : nil
        if let logObs = accessLogObserver {
            NotificationCenter.default.removeObserver(logObs)
            accessLogObserver = nil
        }

        let trackID = track.id
        let gen = playbackGeneration
        let isHLS = currentResolvedStream?.isHLS ?? false

        accessLogObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemNewAccessLogEntry,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.playbackGeneration == gen,
                      self.currentTrack?.id == trackID,
                      let currentItem = self.fallbackPlayer?.currentItem else { return }
                self.updateAudioQualityFromAccessLog(item: currentItem)
            }
        }

        if item.status == .readyToPlay {
            inspectAVPlayerItemQuality(item: item, trackID: trackID, generation: gen, isHLS: isHLS)
        }

        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observedItem.status {
                case .readyToPlay:
                    self.isLoadingStream = false
                    self.inspectAVPlayerItemQuality(item: observedItem, trackID: trackID, generation: gen, isHLS: isHLS)
                    if let seekTarget = self.pendingAVPlayerSeek {
                        self.pendingAVPlayerSeek = nil
                        let cm = CMTime(seconds: seekTarget, preferredTimescale: 600)
                        avPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                if autoPlay && !self.isUserPaused && self.playbackGeneration == gen {
                                    avPlayer.play()
                                    self.isPlaying = true
                                }
                                self.updateNowPlayingInfo()
                            }
                        }
                    }
                    AppLogger.shared.log(.stream, "AVPlayerItem readyToPlay (instant start)")
                case .failed:
                    self.pendingAVPlayerSeek = nil
                    let nsErr = observedItem.error as NSError?
                    let errLogCode = observedItem.errorLog()?.events.last?.errorStatusCode ?? 0
                    let detail = nsErr.map { "\($0.domain) (\($0.code), http=\(errLogCode)): \($0.localizedDescription)" } ?? "Unknown AVPlayer error (http=\(errLogCode))"
                    AppLogger.shared.log(.error, "AVPlayerItem failed: \(detail)")
                    if let nextCand = remainingCandidates.first, self.currentTrack?.id == track.id {
                        AppLogger.shared.log(.stream, "Auto-switching to backup [\(nextCand.sourceName)]...")
                        let tail = Array(remainingCandidates.dropFirst())
                        self.currentResolvedStream = nextCand
                        self.applyResolvedStreamQuality(nextCand)
                        self.beginFallbackAVPlayer(url: nextCand.url, headers: nextCand.headers, track: track, remainingCandidates: tail, startTime: startTime, autoPlay: autoPlay)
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

        self.fallbackPlayer = avPlayer

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            let sec = CMTimeGetSeconds(cmTime)
            let itemDur = avPlayer.currentItem?.duration
            let playingNow = (avPlayer.timeControlStatus == .playing)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.pendingAVPlayerSeek == nil && sec.isFinite && sec >= 0 { self.currentTime = sec }
                if let itemDur {
                    let d = CMTimeGetSeconds(itemDur)
                    if d.isFinite && d > 0 { self.duration = d }
                }
                if self.isLoadingStream && playingNow {
                    self.isLoadingStream = false
                }
                if self.crossfadeTask == nil && avPlayer.volume < 0.98 {
                    avPlayer.volume = 1.0
                }
                // Only if HLS stream doesn't expose an AVAssetTrack for real FFT tap AND visualizer is visibly active
                if playingNow && self.isVisualizerEffectivelyActive && !self.visualizer.isRealFFTActive {
                    let count = self.visualizer.bars.count
                    var subtle = [CGFloat](repeating: 0.08, count: count)
                    for i in 0..<count {
                        let f = Double(i)
                        let v = 0.28 + sin(sec * 4.5 + f * 0.35) * 0.16 + cos(sec * 7.2 - f * 0.55) * 0.12
                        subtle[i] = CGFloat(min(0.75, max(0.08, v)))
                    }
                    self.visualizer.updateSynthetic(bars: subtle)
                }

                // True overlapping auto-crossfade near natural end of AVPlayer track
                let cf = self.library?.crossfadeSeconds ?? 3.0
                if cf > 0.1 && playingNow && !self.isVideoMode && self.duration > cf + 5 && self.repeatMode != .one && self.sleepTimerOption != .endOfTrack {
                    let remaining = self.duration - self.currentTime
                    if remaining <= cf + 1.2 && remaining > 0.4, let curID = self.currentTrack?.id, self.autoCrossfadeTriggeredTrackID != curID {
                        self.autoCrossfadeTriggeredTrackID = curID
                        self.nextTrack()
                        return
                    }
                }

                self.updateNowPlayingElapsedOnly()
                self.syncLiveActivity(force: false)
                self.savePlaybackState(immediate: false)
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

        if startTime > 0.25 {
            currentTime = startTime
            if item.status == .readyToPlay {
                self.pendingAVPlayerSeek = nil
                let cm = CMTime(seconds: startTime, preferredTimescale: 600)
                avPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        if autoPlay {
            avPlayer.play()
            isPlaying = true
        } else {
            avPlayer.pause()
            isPlaying = false
        }
        isLoadingStream = false
        ensureVisualizerRunningIfVisible()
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
        resetAudioQuality()

        let wk = WebKitAudioEngine.shared
        wk.onReady = { [weak self] in
            guard let self, self.currentTrack?.id == track.id else { return }
            self.isLoadingStream = false
            if self.isUserPaused {
                wk.pause()
                self.isPlaying = false
            } else {
                self.isPlaying = true
            }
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
        stopCrossfadeOverlay(restoreIncomingVolume: true)
        dspHandoffTask?.cancel()
        scheduleToken += 1
        engineTimer?.invalidate()
        engineTimer = nil
        playerNodeA.stop()
        playerNodeB.stop()
        playerNodeA.volume = 1.0
        playerNodeB.volume = 0.0
        activePlayerNodeIndex = 0
        fadingOutEngineNode = nil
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
        if let logObs = accessLogObserver {
            NotificationCenter.default.removeObserver(logObs)
            accessLogObserver = nil
        }
        qualityInspectTask?.cancel()
        qualityInspectTask = nil
        fallbackPlayer?.pause()
        fallbackPlayer = nil
        removeEngineVisualizerTap()
        decayMeters()
    }

    // MARK: - Artwork Cache + Dynamic Vibrant Theme + Guaranteed Lock Screen & Dynamic Island Artwork
    private nonisolated static func renderNowPlayingSquareArtwork(from img: UIImage, stripYTLetterbox: Bool = false) -> UIImage {
        let targetSize = CGSize(width: 600, height: 600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        // YouTube 4:3 hqdefault/sddefault thumbnails carry black bars top/bottom for 16:9 videos;
        // slightly zooming the center square eliminates black bars on Dynamic Island & Lock Screen.
        let srcW = max(1, img.size.width)
        let srcH = max(1, img.size.height)
        let ratio = srcW / srcH
        let zoom: CGFloat = (stripYTLetterbox && ratio > 1.25 && ratio < 1.42) ? 1.34 : 1.0
        return renderer.image { _ in
            let aspect = max(targetSize.width / srcW, targetSize.height / srcH) * zoom
            let drawW = srcW * aspect
            let drawH = srcH * aspect
            let drawRect = CGRect(
                x: (targetSize.width - drawW) * 0.5,
                y: (targetSize.height - drawH) * 0.5,
                width: drawW,
                height: drawH
            )
            img.draw(in: drawRect)
        }
    }

    private func applyResolvedArtwork(_ img: UIImage, for track: Track) {
        let cost = SonoraImageCache.byteCost(img)
        artworkImageCache.setObject(img, forKey: track.id as NSString, cost: cost)
        currentArtworkTrackID = track.id
        currentArtworkImage = img
        let theme = ArtworkColorExtractor.extractMonotoneTheme(from: img, cacheKey: track.id)
        withAnimation(.easeInOut(duration: 0.45)) {
            self.dominantColors = theme.palette
            self.accentColor = theme.accent
            self.secondaryAccentColor = theme.secondaryAccent
            self.deepTintColor = theme.deepTint
        }
        updateNowPlayingInfo()
        syncLiveActivity(force: true)
    }

    private func loadLockScreenArtworkAndPalette(for track: Track) {
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
        artworkGeneration &+= 1
        let expectedGen = artworkGeneration

        // 1. Instant hit on strongly-held active-track artwork
        if currentArtworkTrackID == track.id, let activeImg = currentArtworkImage {
            applyResolvedArtwork(activeImg, for: track)
            return
        }

        // Clear stale artwork from any previous track immediately so it never lingers on Lock Screen / Dynamic Island
        if currentArtworkTrackID != track.id {
            currentArtworkTrackID = nil
            currentArtworkImage = nil
        }

        // 2. Instant hit on local NowPlaying NSCache
        if let cached = artworkImageCache.object(forKey: track.id as NSString) {
            applyResolvedArtwork(cached, for: track)
            return
        }

        // 3. Instant reuse of SonoraImageCache.shared (already populated by in-app Search/Home/MiniPlayer/NowPlaying)
        let cacheLookupKeys: [String] = [track.highResArtworkURL?.absoluteString, track.artworkURL]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        for key in cacheLookupKeys {
            if let sharedImg = SonoraImageCache.shared.image(for: key, maxPixelSize: 1200)
                ?? SonoraImageCache.shared.image(for: key, maxPixelSize: 420) {
                let isYT = key.contains("i.ytimg.com")
                let rendered = Self.renderNowPlayingSquareArtwork(from: sharedImg, stripYTLetterbox: isYT)
                applyResolvedArtwork(rendered, for: track)
                return
            }
        }

        // 4. Ordered candidate fallback chain (handles upgraded URLs, raw YT Music URLs, and non-HD YouTube fallbacks)
        var candidateURLs: [URL] = []
        func appendUnique(_ u: URL?) {
            guard let u, !candidateURLs.contains(u) else { return }
            candidateURLs.append(u)
        }
        appendUnique(track.highResArtworkURL)
        if !track.artworkURL.isEmpty { appendUnique(URL(string: track.artworkURL)) }
        if track.id.count == 11 {
            appendUnique(URL(string: "https://i.ytimg.com/vi/\(track.id)/sddefault.jpg"))
            appendUnique(URL(string: "https://i.ytimg.com/vi/\(track.id)/hqdefault.jpg"))
            appendUnique(URL(string: "https://i.ytimg.com/vi/\(track.id)/mqdefault.jpg"))
            appendUnique(URL(string: "https://i.ytimg.com/vi/\(track.id)/0.jpg"))
        }
        guard !candidateURLs.isEmpty else { return }

        artworkLoadTask = Task.detached(priority: .userInitiated) { [weak self] in
            var loadedImage: UIImage? = nil
            var matchedKey: String? = nil

            for u in candidateURLs {
                if Task.isCancelled { return }
                var req = URLRequest(url: u)
                req.timeoutInterval = 10
                req.cachePolicy = .returnCacheDataElseLoad
                guard let (data, resp) = try? await SonoraImageCache.session.data(for: req),
                      let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let img = SonoraImageCache.downsample(data: data, maxPixelSize: 640),
                      img.size.width > 16, img.size.height > 16 else {
                    continue
                }
                // Reject YouTube's notorious 120x90 grey placeholder returned on missing maxresdefault.jpg
                let isYT = u.host?.contains("ytimg.com") == true
                if isYT && img.size.width <= 120 && img.size.height <= 90 {
                    continue
                }
                loadedImage = Self.renderNowPlayingSquareArtwork(from: img, stripYTLetterbox: isYT)
                matchedKey = u.absoluteString
                break
            }

            if Task.isCancelled { return }
            guard let img = loadedImage else { return }
            if let key = matchedKey {
                SonoraImageCache.shared.set(img, for: key, maxPixelSize: 640)
            }
            let theme = ArtworkColorExtractor.extractMonotoneTheme(from: img, cacheKey: track.id)
            let cost = SonoraImageCache.byteCost(img)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.artworkImageCache.setObject(img, forKey: track.id as NSString, cost: cost)
                guard self.artworkGeneration == expectedGen, self.currentTrack?.id == track.id else { return }
                self.currentArtworkTrackID = track.id
                self.currentArtworkImage = img
                self.artworkLoadTask = nil
                withAnimation(.easeInOut(duration: 0.45)) {
                    self.dominantColors = theme.palette
                    self.accentColor = theme.accent
                    self.secondaryAccentColor = theme.secondaryAccent
                    self.deepTintColor = theme.deepTint
                }
                self.updateNowPlayingInfo()
                self.syncLiveActivity(force: true)
            }
        }
    }

    private func resolvedNowPlayingArtwork(for track: Track) -> UIImage {
        if currentArtworkTrackID == track.id, let active = currentArtworkImage {
            return active
        }
        if let cached = artworkImageCache.object(forKey: track.id as NSString) {
            currentArtworkTrackID = track.id
            currentArtworkImage = cached
            return cached
        }
        let cacheKeys = [track.highResArtworkURL?.absoluteString, track.artworkURL]
            .compactMap { $0 }.filter { !$0.isEmpty }
        for key in cacheKeys {
            if let sharedImg = SonoraImageCache.shared.image(for: key, maxPixelSize: 1200)
                ?? SonoraImageCache.shared.image(for: key, maxPixelSize: 420) {
                let rendered = Self.renderNowPlayingSquareArtwork(from: sharedImg, stripYTLetterbox: key.contains("i.ytimg.com"))
                artworkImageCache.setObject(rendered, forKey: track.id as NSString, cost: SonoraImageCache.byteCost(rendered))
                currentArtworkTrackID = track.id
                currentArtworkImage = rendered
                return rendered
            }
        }
        // Self-heal asynchronously if no load is currently in flight (never recurses into updateNowPlayingInfo synchronously)
        if artworkLoadTask == nil {
            loadLockScreenArtworkAndPalette(for: track)
        }
        return Self.placeholderArtworkImage
    }

    private func makeMediaItemArtwork(from img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: CGSize(width: 600, height: 600)) { _ in img }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else { return }
        let artworkImg = resolvedNowPlayingArtwork(for: track)
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album.isEmpty ? "Sonora" : track.album,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : track.durationSeconds,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPMediaItemPropertyArtwork: makeMediaItemArtwork(from: artworkImg)
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlayingElapsedOnly() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else {
            updateNowPlayingInfo()
            return
        }
        if info[MPMediaItemPropertyArtwork] == nil, let track = currentTrack {
            let artworkImg = resolvedNowPlayingArtwork(for: track)
            info[MPMediaItemPropertyArtwork] = makeMediaItemArtwork(from: artworkImg)
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - Lightweight Playback State Persistence & Restore (sonora_playback_state.json)
    private var playbackStateURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sonora_playback_state.json")
    }

    func savePlaybackState(immediate: Bool, syncDisk: Bool = false) {
        guard let track = currentTrack else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if !immediate && (now - lastPlaybackPersistTime) < 5.0 {
            return
        }
        lastPlaybackPersistTime = now

        let dur = duration > 0 ? duration : track.durationSeconds
        var saveTrack = track
        var savePos = max(0, currentTime)
        var saveIdx = currentIndex
        let saveQueue = Array(queue.prefix(80))

        // Near-end guard: avoid restoring a finished track stuck at the very end
        if dur > 10 && savePos >= dur - 2.0 {
            if repeatMode == .one {
                savePos = 0
            } else if saveIdx + 1 < saveQueue.count {
                saveIdx += 1
                saveTrack = saveQueue[saveIdx]
                savePos = 0
            } else if repeatMode == .all, let first = saveQueue.first {
                saveIdx = 0
                saveTrack = first
                savePos = 0
            } else {
                clearPersistedPlaybackState()
                return
            }
        }

        let snapshot = PersistedPlaybackState(
            version: 1,
            currentTrack: saveTrack,
            position: savePos,
            duration: saveTrack.id == track.id ? dur : saveTrack.durationSeconds,
            queue: saveQueue.isEmpty ? [saveTrack] : saveQueue,
            currentIndex: min(max(0, saveIdx), max(0, (saveQueue.isEmpty ? 1 : saveQueue.count) - 1)),
            wasPlaying: isPlaying,
            repeatMode: repeatMode,
            isShuffleEnabled: isShuffleEnabled,
            isRadioMixActive: isRadioMixActive && hasUpcomingRadioTracks,
            radioTrackIDs: radioTrackIDs.isEmpty ? nil : Array(radioTrackIDs),
            savedAt: Date()
        )
        let targetURL = playbackStateURL
        if syncDisk {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: targetURL, options: .atomic)
            }
        } else {
            Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snapshot) {
                    try? data.write(to: targetURL, options: .atomic)
                }
            }
        }
    }

    private func clearPersistedPlaybackState() {
        try? FileManager.default.removeItem(at: playbackStateURL)
    }

    private func restorePersistedPlaybackIfNeeded() {
        guard !didAttemptPlaybackRestore else { return }
        didAttemptPlaybackRestore = true
        guard currentTrack == nil else { return }
        guard let data = try? Data(contentsOf: playbackStateURL),
              let saved = try? JSONDecoder().decode(PersistedPlaybackState.self, from: data) else {
            return
        }

        let restoredQueue = saved.queue.isEmpty ? [saved.currentTrack] : saved.queue
        var idx = saved.currentIndex
        if !restoredQueue.indices.contains(idx) || restoredQueue[idx].id != saved.currentTrack.id {
            idx = restoredQueue.firstIndex(where: { $0.id == saved.currentTrack.id }) ?? 0
        }

        var track = restoredQueue[idx]
        var pos = max(0, saved.position)
        let dur = saved.duration > 0 ? saved.duration : track.durationSeconds

        // Near-end guard on restore
        if dur > 10 && pos >= dur - 2.0 {
            if saved.repeatMode == .one {
                pos = 0
            } else if idx + 1 < restoredQueue.count {
                idx += 1
                track = restoredQueue[idx]
                pos = 0
            } else if saved.repeatMode == .all, let first = restoredQueue.first {
                idx = 0
                track = first
                pos = 0
            } else {
                clearPersistedPlaybackState()
                return
            }
        }

        isRestoringPlaybackState = true
        queue = restoredQueue
        currentIndex = idx
        currentTrack = track
        duration = track.id == saved.currentTrack.id ? max(dur, track.durationSeconds) : track.durationSeconds
        currentTime = pos
        repeatMode = saved.repeatMode
        isShuffleEnabled = saved.isShuffleEnabled
        radioTrackIDs = Set(saved.radioTrackIDs ?? [])
        if library?.filterAICovers == true {
            purgeFlaggedUpcomingRadioTracks(advanceIfCurrentFlagged: false)
        }
        isRadioMixActive = saved.isRadioMixActive && hasUpcomingRadioTracks
        errorMessage = nil
        resetAudioQuality()
        isRestoringPlaybackState = false
        if library?.filterAICovers == true && hasUpcomingRadioTracks {
            enrichUpcomingRadioQueue()
        }

        loadLockScreenArtworkAndPalette(for: track)
        updateNowPlayingInfo()

        if saved.wasPlaying {
            pendingRestoreTrackID = nil
            startPlayback(of: track, expandRadioIfNeeded: false, initialSeekTime: pos, autoPlay: true)
            AppLogger.shared.log(.info, "Restored playback (playing) '\(track.title)' at \(Int(pos))s")
        } else {
            pendingRestoreTrackID = track.id
            isPlaying = false
            isUserPaused = true
            shouldResumeAfterInterruption = false
            if let lib = library, lib.isDownloaded(track.id) {
                let localURL = lib.localAudioURL(for: track.id)
                if FileManager.default.fileExists(atPath: localURL.path) {
                    inspectLocalAudioQuality(url: localURL, trackID: track.id, generation: playbackGeneration)
                }
            } else if let cached = YouTubeMusicService.shared.cachedTempM4AIfExists(trackID: track.id, preferMaxQuality: library?.preferMaxQuality ?? true) {
                inspectLocalAudioQuality(url: cached, trackID: track.id, generation: playbackGeneration)
            }
            AppLogger.shared.log(.info, "Restored playback (paused) '\(track.title)' at \(Int(pos))s")
        }
    }
}
