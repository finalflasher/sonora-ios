import Foundation
import AVFoundation
import MediaToolbox
import Accelerate
import SwiftUI
import Combine
import QuartzCore
import os

/// Lock-free / unfair-lock visibility gate checked at the very first line of audio callbacks.
/// When false, audio taps perform zero sample copies, zero DSP dispatches, and zero allocations.
final class VisualizerGate: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)

    var isActive: Bool {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

/// Pre-allocated fixed-capacity flat ring buffer for 40-band FFT frames.
/// Eliminates all per-frame [[CGFloat]] heap allocations and Task { @MainActor } hops on the hot audio path.
final class VisualizerFrameRing: Sendable {
    static let bandCount = 40
    static let capacity = 36

    private struct Storage: Sendable {
        var buffer = [Float](repeating: 0.04, count: VisualizerFrameRing.capacity * VisualizerFrameRing.bandCount)
        var head: Int = 0
        var tail: Int = 0
        var count: Int = 0
        var lastRealFFTTime: CFAbsoluteTime = 0
        var lastSignalTime: CFAbsoluteTime = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    func pushRealFrame(_ frame: [Float]) {
        guard frame.count >= Self.bandCount else { return }
        let now = CFAbsoluteTimeGetCurrent()
        lock.withLock { s in
            if s.count == Self.capacity {
                s.head = (s.head + 1) % Self.capacity
                s.count -= 1
            }
            let base = s.tail * Self.bandCount
            for i in 0..<Self.bandCount {
                s.buffer[base + i] = frame[i]
            }
            s.tail = (s.tail + 1) % Self.capacity
            s.count += 1
            s.lastRealFFTTime = now
            s.lastSignalTime = now
        }
    }

    func pushSyntheticFrame(_ frame: [CGFloat]) {
        guard frame.count >= Self.bandCount else { return }
        let now = CFAbsoluteTimeGetCurrent()
        lock.withLock { s in
            if s.count == Self.capacity {
                s.head = (s.head + 1) % Self.capacity
                s.count -= 1
            }
            let base = s.tail * Self.bandCount
            for i in 0..<Self.bandCount {
                s.buffer[base + i] = Float(frame[i])
            }
            s.tail = (s.tail + 1) % Self.capacity
            s.count += 1
            s.lastSignalTime = now
        }
    }

    func popFrame(into dst: inout [CGFloat]) -> Bool {
        guard dst.count >= Self.bandCount else { return false }
        return lock.withLock { s in
            guard s.count > 0 else { return false }
            // Drain slightly faster if burst queue built up so visualizer stays tightly synced to audio
            if s.count > 24 {
                s.head = (s.head + 1) % Self.capacity
                s.count -= 1
            }
            let base = s.head * Self.bandCount
            for i in 0..<Self.bandCount {
                dst[i] = CGFloat(s.buffer[base + i])
            }
            s.head = (s.head + 1) % Self.capacity
            s.count -= 1
            return true
        }
    }

    func isRealFFTRecent(now: CFAbsoluteTime) -> Bool {
        lock.withLock { (now - $0.lastRealFFTTime) < 0.85 }
    }

    func lastSignalTimestamp() -> CFAbsoluteTime {
        lock.withLock { $0.lastSignalTime }
    }

    func clear() {
        lock.withLock { s in
            s.head = 0
            s.tail = 0
            s.count = 0
            s.lastRealFFTTime = 0
            s.lastSignalTime = 0
        }
    }
}

/// Weak NSObject trampoline so CADisplayLink never creates a retain cycle with VisualizerModel.
private final class VisualizerDisplayLinkProxy: NSObject {
    weak var owner: VisualizerModel?

    init(owner: VisualizerModel) {
        self.owner = owner
    }

    @objc func onDisplayLink(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            owner?.tickDisplayLink()
        }
    }
}

/// Isolated 60fps vsync-paced ObservableObject for silky-smooth, stabilized real-time spectrum bars.
/// Runs CADisplayLink ONLY while visibly mounted, playing, foregrounded, and not mid-swipe-down.
@MainActor
final class VisualizerModel: ObservableObject {
    private(set) var bars: [CGFloat] = Array(repeating: 0.04, count: VisualizerFrameRing.bandCount)
    private(set) var frameRevision: UInt64 = 0

    let fftGate = VisualizerGate()
    let frameRing = VisualizerFrameRing()

    /// Non-published real-FFT recency check (used by AudioPlayerManager HLS fallback only).
    var isRealFFTActive: Bool {
        frameRing.isRealFFTRecent(now: CFAbsoluteTimeGetCurrent())
    }

    // Live real-time tunable physics (synced from LibraryStore sliders)
    var sensitivity: Double = 1.00
    var smoothness: Double = 0.90

    private var isVisibleActive: Bool = false
    private var isInteractionPaused: Bool = false
    private var isPlaybackActive: Bool = false

    private var currentTarget: [CGFloat] = Array(repeating: 0.04, count: VisualizerFrameRing.bandCount)
    private var rawPopScratch: [CGFloat] = Array(repeating: 0.04, count: VisualizerFrameRing.bandCount)
    private var displayLink: CADisplayLink?
    private var displayLinkProxy: VisualizerDisplayLinkProxy?

    private var shouldRunDisplayLink: Bool {
        isVisibleActive && !isInteractionPaused
    }

    func setVisibleActive(_ visible: Bool) {
        guard isVisibleActive != visible else { return }
        isVisibleActive = visible
        syncPipelineState(resetBarsOnStop: !visible)
    }

    func setInteractionPaused(_ paused: Bool) {
        guard isInteractionPaused != paused else { return }
        isInteractionPaused = paused
        // Freeze bars at current height during swipe-down drag so snap-back resumes seamlessly
        syncPipelineState(resetBarsOnStop: false)
    }

    func setPlaybackActive(_ playing: Bool) {
        isPlaybackActive = playing
        fftGate.isActive = isVisibleActive && !isInteractionPaused && isPlaybackActive
        if playing && shouldRunDisplayLink {
            ensureDisplayLink()
        }
    }

    private func syncPipelineState(resetBarsOnStop: Bool) {
        let active = isVisibleActive && !isInteractionPaused
        fftGate.isActive = active && isPlaybackActive
        if active {
            if isPlaybackActive {
                ensureDisplayLink()
            }
        } else {
            stopDisplayLink()
            frameRing.clear()
            if resetBarsOnStop {
                resetBarsToFloor()
            }
        }
    }

    /// Single-frame convenience for HLS fallback animation (only when visibly active).
    func updateSynthetic(bars newBars: [CGFloat]) {
        guard shouldRunDisplayLink, isPlaybackActive else { return }
        frameRing.pushSyntheticFrame(newBars)
        ensureDisplayLink()
    }

    private func ensureDisplayLink() {
        guard displayLink == nil, shouldRunDisplayLink else { return }
        let proxy = VisualizerDisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(VisualizerDisplayLinkProxy.onDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLinkProxy = proxy
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
    }

    private func resetBarsToFloor() {
        var changed = false
        for i in 0..<currentTarget.count {
            currentTarget[i] = 0.04
            if abs(bars[i] - 0.04) > 0.001 {
                changed = true
            }
        }
        if changed {
            objectWillChange.send()
            for i in 0..<bars.count {
                bars[i] = 0.04
            }
            frameRevision &+= 1
        }
    }

    func tickDisplayLink() {
        guard shouldRunDisplayLink else {
            stopDisplayLink()
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        let popped = frameRing.popFrame(into: &rawPopScratch)
        if popped {
            let gain = Double(min(1.90, max(0.10, sensitivity)))
            let n = min(currentTarget.count, rawPopScratch.count)
            for i in 0..<n {
                // Soft-knee asymptotic compression: preserves quiet dynamics & sensitivity control,
                // prevents flat-top clamping even at max sensitivity (1.90x), reserves ~8% top headroom.
                let base = max(0.0, Double(rawPopScratch[i]) - 0.04)
                let driven = base * gain
                let compressed = 0.04 + 0.88 * tanh(driven * 1.18)
                currentTarget[i] = CGFloat(min(0.92, max(0.04, compressed)))
            }
        } else if (now - frameRing.lastSignalTimestamp()) > 0.65 {
            for i in 0..<currentTarget.count {
                currentTarget[i] = 0.04
            }
        }

        var anyMoving = false
        let s = CGFloat(min(1.27, max(0.53, smoothness)))
        let riseRate: CGFloat = 0.56 - s * 0.36   // 0.52 (energetic) -> 0.23 (ultra-smooth)
        let fallRate: CGFloat = 0.28 - s * 0.20   // 0.26 (snappy)    -> 0.096 (silky damped)

        for i in 0..<bars.count {
            let cur = bars[i]
            let tgt = currentTarget[i]
            let rate: CGFloat = tgt > cur ? riseRate : fallRate
            let next = cur + (tgt - cur) * rate
            if abs(next - cur) > 0.0012 {
                anyMoving = true
            }
            rawPopScratch[i] = next
        }

        if anyMoving {
            objectWillChange.send()
            for i in 0..<bars.count {
                bars[i] = rawPopScratch[i]
            }
            frameRevision &+= 1
        }

        // Keep CADisplayLink alive while visibly active and playing (through startup, buffering,
        // track switches, seeks, and quiet passages); stop only once paused and settled at floor.
        if !isPlaybackActive && !anyMoving {
            stopDisplayLink()
        }
    }

    func reset() {
        frameRing.clear()
        resetBarsToFloor()
        if shouldRunDisplayLink && isPlaybackActive {
            fftGate.isActive = true
            ensureDisplayLink()
        } else {
            stopDisplayLink()
        }
    }
}

/// Studio-grade 2048-point vDSP FFT analyzer running completely off both the real-time audio thread
/// and the main thread. Audio callbacks only copy samples into a pre-allocated ring buffer and
/// schedule a single background DSP drain; zero per-frame heap allocations on the hot path.
/// Left = Sub-Bass & Bass (32–220 Hz), Center = Vocals & Mids (220 Hz–3.8 kHz), Right = Treble & Air (3.8–15.5 kHz)
final class RealTimeFFTProcessor: @unchecked Sendable {
    private let fftSize = 2048
    private let log2n: vDSP_Length = 11 // 2^11 = 2048 (21.5 Hz bin resolution)
    private let bandCount = VisualizerFrameRing.bandCount
    private let gate: VisualizerGate
    private let frameRing: VisualizerFrameRing

    private let dspQueue = DispatchQueue(label: "com.sonora.fft.dsp", qos: .userInitiated)

    // Lock-protected pre-allocated audio staging ring (audio thread -> dspQueue, zero allocations)
    private struct StagingRing: Sendable {
        static let capacity = 16_384
        var samples = [Float](repeating: 0, count: StagingRing.capacity)
        var readIdx: Int = 0
        var writeIdx: Int = 0
        var available: Int = 0
        var sampleRate: Double = 44100.0
        var isScheduled: Bool = false
    }
    private let stagingLock = OSAllocatedUnfairLock(initialState: StagingRing())

    // DSP-queue-exclusive scratch buffers (never touched from audio or main threads)
    private var drainScratch: [Float]
    private var fftSetup: FFTSetup?
    private var window: [Float]
    private var realIn: [Float]
    private var imagIn: [Float]
    private var magnitudes: [Float]
    private var sampleRing: [Float]
    private var windowedScratch: [Float]
    private var rawDBScratch: [Float]
    private var rawNormScratch: [Float]
    private var outBarsScratch: [Float]

    // Precomputed per-sample-rate frequency bin tables (eliminates 80x pow() calls per frame)
    private var cachedSampleRate: Double = 0
    private var loBins: [Int]
    private var hiBins: [Int]
    private var invBinCounts: [Float]
    private var tiltWeights: [Float]

    private var samplesSinceLastHop: Int = 0
    private var ringFilled: Int = 0
    private var runningFloor: Float = -42.0
    private var runningPeak: Float = -8.0

    init(gate: VisualizerGate, frameRing: VisualizerFrameRing) {
        self.gate = gate
        self.frameRing = frameRing
        self.drainScratch = [Float](repeating: 0, count: StagingRing.capacity)
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        self.window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&self.window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        self.realIn = [Float](repeating: 0, count: fftSize / 2)
        self.imagIn = [Float](repeating: 0, count: fftSize / 2)
        self.magnitudes = [Float](repeating: 0, count: fftSize / 2)
        self.sampleRing = [Float](repeating: 0, count: fftSize)
        self.windowedScratch = [Float](repeating: 0, count: fftSize)
        self.rawDBScratch = [Float](repeating: -60.0, count: bandCount)
        self.rawNormScratch = [Float](repeating: 0.04, count: bandCount)
        self.outBarsScratch = [Float](repeating: 0.04, count: bandCount)
        self.loBins = [Int](repeating: 1, count: bandCount)
        self.hiBins = [Int](repeating: 1, count: bandCount)
        self.invBinCounts = [Float](repeating: 1.0, count: bandCount)
        self.tiltWeights = [Float](repeating: 1.0, count: bandCount)
        for b in 0..<bandCount {
            let pos = Double(b) / Double(bandCount - 1)
            if pos < 0.30 {
                self.tiltWeights[b] = Float(0.38 + (pos / 0.30) * 0.34)
            } else if pos < 0.68 {
                self.tiltWeights[b] = Float(0.72 + ((pos - 0.30) / 0.38) * 0.53)
            } else {
                self.tiltWeights[b] = Float(1.25 + ((pos - 0.68) / 0.32) * 0.70)
            }
        }
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    /// Real-time audio callback entry point: minimal lock + memcpy only, zero allocations, never runs FFT here.
    func enqueueSamples(_ ptr: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        guard gate.isActive, count > 0 else { return }
        let sr = sampleRate > 8000 ? sampleRate : 44100.0

        let shouldSchedule: Bool = stagingLock.withLock { s in
            s.sampleRate = sr
            let cap = StagingRing.capacity
            // If incoming chunk exceeds capacity, keep the newest tail
            let srcOffset = count > cap ? (count - cap) : 0
            let toCopy = min(count, cap)

            // Drop oldest unread samples if ring would overflow
            let overflow = (s.available + toCopy) - cap
            if overflow > 0 {
                s.readIdx = (s.readIdx + overflow) % cap
                s.available -= overflow
            }

            let writeIdx = s.writeIdx
            let firstPart = min(toCopy, cap - writeIdx)
            s.samples.withUnsafeMutableBufferPointer { dst in
                guard let base = dst.baseAddress else { return }
                memcpy(base.advanced(by: writeIdx), ptr.advanced(by: srcOffset), firstPart * MemoryLayout<Float>.size)
                let rem = toCopy - firstPart
                if rem > 0 {
                    memcpy(base, ptr.advanced(by: srcOffset + firstPart), rem * MemoryLayout<Float>.size)
                }
            }
            s.writeIdx = (s.writeIdx + toCopy) % cap
            s.available += toCopy

            if !s.isScheduled {
                s.isScheduled = true
                return true
            }
            return false
        }

        if shouldSchedule {
            dspQueue.async { [weak self] in
                self?.drainAudioRingOnDSPQueue()
            }
        }
    }

    private func drainAudioRingOnDSPQueue() {
        while true {
            var drainedCount = 0
            var sr = 44100.0

            stagingLock.withLock { s in
                if !gate.isActive {
                    s.readIdx = 0
                    s.writeIdx = 0
                    s.available = 0
                    s.isScheduled = false
                    drainedCount = 0
                    return
                }
                let avail = s.available
                guard avail > 0 else {
                    s.isScheduled = false
                    drainedCount = 0
                    return
                }
                sr = s.sampleRate
                let cap = StagingRing.capacity
                let readIdx = s.readIdx
                let firstPart = min(avail, cap - readIdx)
                s.samples.withUnsafeBufferPointer { src in
                    drainScratch.withUnsafeMutableBufferPointer { dst in
                        guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                        memcpy(dBase, sBase.advanced(by: readIdx), firstPart * MemoryLayout<Float>.size)
                        let rem = avail - firstPart
                        if rem > 0 {
                            memcpy(dBase.advanced(by: firstPart), sBase, rem * MemoryLayout<Float>.size)
                        }
                    }
                }
                s.readIdx = (s.readIdx + avail) % cap
                s.available = 0
                drainedCount = avail
            }

            guard drainedCount > 0 else { return }
            processDrainedSamples(count: drainedCount, sampleRate: sr)
        }
    }

    private func updateBinTableIfNeeded(sampleRate sr: Double) {
        guard abs(sr - cachedSampleRate) > 1.0 else { return }
        cachedSampleRate = sr
        let halfN = fftSize / 2
        let binHz = sr / Double(fftSize)
        let minFreq = 32.0
        let maxFreq = min(15500.0, sr * 0.46)
        let logMin = log10(minFreq)
        let logMax = log10(maxFreq)

        for b in 0..<bandCount {
            let f0 = pow(10.0, logMin + (logMax - logMin) * (Double(b) / Double(bandCount)))
            let f1 = pow(10.0, logMin + (logMax - logMin) * (Double(b + 1) / Double(bandCount)))
            let lo = max(1, min(halfN - 1, Int(floor(f0 / binHz))))
            let hi = max(lo, min(halfN - 1, Int(ceil(f1 / binHz))))
            loBins[b] = lo
            hiBins[b] = hi
            invBinCounts[b] = 1.0 / Float(max(1, hi - lo + 1))
        }
    }

    private func processDrainedSamples(count: Int, sampleRate sr: Double) {
        guard count > 0, let setup = fftSetup, gate.isActive else { return }
        updateBinTableIfNeeded(sampleRate: sr)
        // Exact 60fps hop size (~735 samples at 44.1 kHz, ~800 samples at 48 kHz)
        let hopSize = max(512, Int(sr / 60.0))

        var idx = 0
        while idx < count {
            guard gate.isActive else { return }
            let needed = hopSize - samplesSinceLastHop
            let take = min(needed, count - idx)

            if take >= fftSize {
                let start = idx + (take - fftSize)
                sampleRing.withUnsafeMutableBufferPointer { dst in
                    drainScratch.withUnsafeBufferPointer { src in
                        guard let dBase = dst.baseAddress, let sBase = src.baseAddress else { return }
                        memcpy(dBase, sBase.advanced(by: start), fftSize * MemoryLayout<Float>.size)
                    }
                }
                ringFilled = fftSize
            } else {
                sampleRing.withUnsafeMutableBufferPointer { dst in
                    drainScratch.withUnsafeBufferPointer { src in
                        guard let dBase = dst.baseAddress, let sBase = src.baseAddress else { return }
                        memmove(dBase, dBase.advanced(by: take), (fftSize - take) * MemoryLayout<Float>.size)
                        memcpy(dBase.advanced(by: fftSize - take), sBase.advanced(by: idx), take * MemoryLayout<Float>.size)
                    }
                }
                ringFilled = min(fftSize, ringFilled + take)
            }

            idx += take
            samplesSinceLastHop += take

            if samplesSinceLastHop >= hopSize {
                samplesSinceLastHop = 0
                if ringFilled >= 1024 && gate.isActive {
                    computeSingleFFTFrameIntoRing(setup: setup)
                }
            }
        }
    }

    private func computeSingleFFTFrameIntoRing(setup: FFTSetup) {
        vDSP_vmul(sampleRing, 1, window, 1, &windowedScratch, 1, vDSP_Length(fftSize))

        let halfN = fftSize / 2
        realIn.withUnsafeMutableBufferPointer { rBuf in
            imagIn.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                windowedScratch.withUnsafeBufferPointer { wBuf in
                    wBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                        vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(halfN))
            }
        }

        let invFFTSizeScale: Float = 18.0 / Float(fftSize)
        var frameSumDB: Float = 0
        var framePeakDB: Float = -60.0

        for b in 0..<bandCount {
            let loBin = loBins[b]
            let hiBin = hiBins[b]

            var peak: Float = 0
            var sum: Float = 0
            for k in loBin...hiBin {
                let m = magnitudes[k]
                sum += m
                if m > peak { peak = m }
            }
            let avg = sum * invBinCounts[b]
            let energy = sqrtf(peak * 0.65 + avg * 0.35) * invFFTSizeScale
            let db = 20.0 * log10f(max(1e-6, energy * tiltWeights[b]))
            rawDBScratch[b] = db
            frameSumDB += db
            if db > framePeakDB { framePeakDB = db }
        }

        // Dual-envelope AGC: slow floor tracker + fast-attack / slow-release peak tracker with +5 dB headroom
        let meanDB = frameSumDB / Float(bandCount)
        let targetFloor = max(-48.0, min(-26.0, meanDB - 10.0))
        runningFloor = runningFloor * 0.96 + targetFloor * 0.04

        let peakAlpha: Float = framePeakDB > runningPeak ? 0.18 : 0.015
        runningPeak = runningPeak * (1.0 - peakAlpha) + max(-22.0, framePeakDB) * peakAlpha
        let ceiling = max(runningFloor + 26.0, runningPeak + 5.0)
        let span = max(24.0, ceiling - runningFloor)
        let invSpan = 1.0 / span

        for b in 0..<bandCount {
            let rel = max(0.0, (rawDBScratch[b] - runningFloor) * invSpan)
            let lifted = powf(rel, 1.15)
            let soft = lifted / (1.0 + 0.30 * lifted)
            rawNormScratch[b] = max(0.04, min(0.95, 0.04 + soft * 0.92))
        }

        // 3-tap spatial smoothing [0.22, 0.56, 0.22] into pre-allocated scratch (zero allocation)
        for b in 0..<bandCount {
            let left = b > 0 ? rawNormScratch[b - 1] : rawNormScratch[b]
            let mid = rawNormScratch[b]
            let right = b < bandCount - 1 ? rawNormScratch[b + 1] : rawNormScratch[b]
            outBarsScratch[b] = left * 0.22 + mid * 0.56 + right * 0.22
        }

        frameRing.pushRealFrame(outBarsScratch)
    }
}

/// Attaches a real-time 60fps MTAudioProcessingTap to an AVPlayerItem's audio track.
/// Audio-thread callback checks `gate.isActive` first: pure passthrough (zero copy/FFT/alloc) when hidden.
final class AVPlayerSpectrumTap {
    private final class TapContext {
        let gate: VisualizerGate
        let processor: RealTimeFFTProcessor
        var sampleRate: Double = 44100.0
        init(gate: VisualizerGate, processor: RealTimeFFTProcessor) {
            self.gate = gate
            self.processor = processor
        }
    }

    static func attach(to item: AVPlayerItem, gate: VisualizerGate, frameRing: VisualizerFrameRing) {
        Task {
            do {
                let tracks = try await item.asset.loadTracks(withMediaType: .audio)
                guard let audioTrack = tracks.first else { return }

                let ctx = TapContext(
                    gate: gate,
                    processor: RealTimeFFTProcessor(gate: gate, frameRing: frameRing)
                )
                let unmanagedCtx = Unmanaged.passRetained(ctx).toOpaque()

                var callbacks = MTAudioProcessingTapCallbacks(
                    version: kMTAudioProcessingTapCallbacksVersion_0,
                    clientInfo: unmanagedCtx,
                    init: { _, clientInfo, tapStorageOut in
                        tapStorageOut.pointee = clientInfo
                    },
                    finalize: { tap in
                        let storage = MTAudioProcessingTapGetStorage(tap)
                        Unmanaged<TapContext>.fromOpaque(storage).release()
                    },
                    prepare: { tap, _, processingFormat in
                        let storage = MTAudioProcessingTapGetStorage(tap)
                        let c = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()
                        c.sampleRate = processingFormat.pointee.mSampleRate
                    },
                    unprepare: { _ in },
                    process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                        let status = MTAudioProcessingTapGetSourceAudio(
                            tap,
                            numberFrames,
                            bufferListInOut,
                            flagsOut,
                            nil,
                            numberFramesOut
                        )
                        guard status == noErr else { return }

                        let storage = MTAudioProcessingTapGetStorage(tap)
                        let c = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()
                        guard c.gate.isActive else { return }

                        let frames = Int(numberFramesOut.pointee)
                        guard frames > 0 else { return }

                        let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                        if let first = abl.first, let mData = first.mData {
                            let floatPtr = mData.assumingMemoryBound(to: Float.self)
                            c.processor.enqueueSamples(floatPtr, count: frames, sampleRate: c.sampleRate)
                        }
                    }
                )

                var tapOut: Unmanaged<MTAudioProcessingTap>?
                let err = MTAudioProcessingTapCreate(
                    kCFAllocatorDefault,
                    &callbacks,
                    kMTAudioProcessingTapCreationFlag_PostEffects,
                    &tapOut
                )
                guard err == noErr, let tap = tapOut?.takeRetainedValue() else {
                    Unmanaged<TapContext>.fromOpaque(unmanagedCtx).release()
                    return
                }

                let params = AVMutableAudioMixInputParameters(track: audioTrack)
                params.audioTapProcessor = tap
                let mix = AVMutableAudioMix()
                mix.inputParameters = [params]

                await MainActor.run {
                    item.audioMix = mix
                    AppLogger.shared.log(.stream, "Real-time 60fps 2048-pt vDSP FFT tap active")
                }
            } catch {
                // HLS fallback handled by AudioPlayerManager
            }
        }
    }
}
