import Foundation
import AVFoundation
import MediaToolbox
import Accelerate
import SwiftUI

/// Isolated 60fps FIFO-paced ObservableObject for silky-smooth, stabilized real-time spectrum bars.
/// Consumes bursty MTAudioProcessingTap / AVAudioEngine FFT slices at an exact 60fps cadence (16.6ms)!
@MainActor
final class VisualizerModel: ObservableObject {
    @Published var bars: [CGFloat] = Array(repeating: 0.04, count: 40)
    @Published var isRealFFTActive: Bool = false

    // Live real-time tunable physics (synced from LibraryStore sliders)
    var sensitivity: Double = 1.00
    var smoothness: Double = 0.90

    private var frameQueue: [[CGFloat]] = []
    private var currentTarget: [CGFloat] = Array(repeating: 0.04, count: 40)
    private var displayTimer: Timer?
    private var lastSignalTime: CFAbsoluteTime = 0

    /// Enqueue one or more 60fps FFT slices computed from a decoded audio buffer
    func enqueueFrames(_ frames: [[CGFloat]], realFFT: Bool) {
        guard !frames.isEmpty else { return }
        self.isRealFFTActive = realFFT
        self.lastSignalTime = CFAbsoluteTimeGetCurrent()
        frameQueue.append(contentsOf: frames)
        // Keep queue bounded (~0.6s max latency) so visualizer stays tightly synced to audio
        if frameQueue.count > 36 {
            frameQueue.removeFirst(frameQueue.count - 36)
        }
        ensureDisplayTimer()
    }

    /// Single-frame convenience (used by HLS fallback animation)
    func update(bars newBars: [CGFloat], realFFT: Bool) {
        enqueueFrames([newBars], realFFT: realFFT)
    }

    private func ensureDisplayTimer() {
        guard displayTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick60FPS()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
    }

    private func tick60FPS() {
        let now = CFAbsoluteTimeGetCurrent()
        if !frameQueue.isEmpty {
            // Pop next true 60fps FFT slice (drain slightly faster if burst queue built up)
            if frameQueue.count > 24 {
                frameQueue.removeFirst()
            }
            let nextSlice = frameQueue.removeFirst()
            let gain = CGFloat(min(1.90, max(0.10, sensitivity)))
            let n = min(currentTarget.count, nextSlice.count)
            for i in 0..<n {
                currentTarget[i] = min(1.0, max(0.04, nextSlice[i] * gain))
            }
        } else if (now - lastSignalTime) > 0.65 {
            for i in 0..<currentTarget.count {
                currentTarget[i] = 0.04
            }
        }

        var updated = bars
        var anyMoving = false
        let s = CGFloat(min(1.27, max(0.53, smoothness)))
        let riseRate: CGFloat = 0.56 - s * 0.36   // 0.52 (energetic) -> 0.23 (ultra-smooth)
        let fallRate: CGFloat = 0.28 - s * 0.20   // 0.26 (snappy)    -> 0.096 (silky damped)
        for i in 0..<updated.count {
            let cur = updated[i]
            let tgt = currentTarget[i]
            let rate: CGFloat = tgt > cur ? riseRate : fallRate
            let next = cur + (tgt - cur) * rate
            if abs(next - cur) > 0.0012 {
                anyMoving = true
            }
            updated[i] = next
        }
        bars = updated

        if frameQueue.isEmpty && (now - lastSignalTime) > 0.65 && !anyMoving {
            displayTimer?.invalidate()
            displayTimer = nil
        }
    }

    func reset() {
        displayTimer?.invalidate()
        displayTimer = nil
        frameQueue.removeAll()
        isRealFFTActive = false
        currentTarget = Array(repeating: 0.04, count: 40)
        bars = Array(repeating: 0.04, count: 40)
    }
}

/// Studio-grade 2048-point vDSP FFT analyzer that slices ANY bursty audio buffer into
/// exact 60fps (~16.6ms) hops so MTAudioProcessingTap & AVAudioEngine BOTH deliver true 60fps!
/// Left = Sub-Bass & Bass (32–220 Hz), Center = Vocals & Mids (220 Hz–3.8 kHz), Right = Treble & Air (3.8–15.5 kHz)
final class RealTimeFFTProcessor {
    private let fftSize = 2048
    private let log2n: vDSP_Length = 11 // 2^11 = 2048 (21.5 Hz bin resolution)
    private let bandCount = 40
    private var fftSetup: FFTSetup?
    private var window: [Float]
    private var realIn: [Float]
    private var imagIn: [Float]
    private var magnitudes: [Float]
    private var sampleRing: [Float]
    private var samplesSinceLastHop: Int = 0
    private var ringFilled: Int = 0
    private var runningFloor: Float = -38.0
    private let onFrames: ([[CGFloat]]) -> Void

    init(onFrames: @escaping ([[CGFloat]]) -> Void) {
        self.onFrames = onFrames
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        self.window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&self.window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        self.realIn = [Float](repeating: 0, count: fftSize / 2)
        self.imagIn = [Float](repeating: 0, count: fftSize / 2)
        self.magnitudes = [Float](repeating: 0, count: fftSize / 2)
        self.sampleRing = [Float](repeating: 0, count: fftSize)
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    func processSamples(_ ptr: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        guard count > 0, let setup = fftSetup else { return }
        let sr = sampleRate > 8000 ? sampleRate : 44100.0
        // Exact 60fps hop size (~735 samples at 44.1 kHz, ~800 samples at 48 kHz)
        let hopSize = max(512, Int(sr / 60.0))

        var produced: [[CGFloat]] = []
        var idx = 0

        while idx < count {
            let needed = hopSize - samplesSinceLastHop
            let take = min(needed, count - idx)

            // Shift sliding 2048-sample ring left by `take` and append new samples
            if take >= fftSize {
                let start = idx + (take - fftSize)
                for i in 0..<fftSize { sampleRing[i] = ptr[start + i] }
                ringFilled = fftSize
            } else {
                sampleRing.withUnsafeMutableBufferPointer { buf in
                    memmove(buf.baseAddress!, buf.baseAddress!.advanced(by: take), (fftSize - take) * MemoryLayout<Float>.size)
                }
                let offset = fftSize - take
                for i in 0..<take { sampleRing[offset + i] = ptr[idx + i] }
                ringFilled = min(fftSize, ringFilled + take)
            }

            idx += take
            samplesSinceLastHop += take

            if samplesSinceLastHop >= hopSize {
                samplesSinceLastHop = 0
                if ringFilled >= 1024 {
                    produced.append(computeSingleFFTFrame(setup: setup, sr: sr))
                }
            }
        }

        if !produced.isEmpty {
            onFrames(produced)
        }
    }

    private func computeSingleFFTFrame(setup: FFTSetup, sr: Double) -> [CGFloat] {
        var windowed = [Float](repeating: 0, count: fftSize)
        vDSP_vmul(sampleRing, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

        let halfN = fftSize / 2
        realIn.withUnsafeMutableBufferPointer { rBuf in
            imagIn.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                windowed.withUnsafeBufferPointer { wBuf in
                    wBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                        vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(halfN))
            }
        }

        let binHz = sr / Double(fftSize)
        let minFreq = 32.0
        let maxFreq = min(15500.0, sr * 0.46)
        let logMin = log10(minFreq)
        let logMax = log10(maxFreq)

        var rawDB = [Float](repeating: -60.0, count: bandCount)
        var frameSumDB: Float = 0

        for b in 0..<bandCount {
            let f0 = pow(10.0, logMin + (logMax - logMin) * (Double(b) / Double(bandCount)))
            let f1 = pow(10.0, logMin + (logMax - logMin) * (Double(b + 1) / Double(bandCount)))
            let loBin = max(1, min(halfN - 1, Int(floor(f0 / binHz))))
            let hiBin = max(loBin, min(halfN - 1, Int(ceil(f1 / binHz))))

            var peak: Float = 0
            var sum: Float = 0
            for k in loBin...hiBin {
                let m = magnitudes[k]
                sum += m
                if m > peak { peak = m }
            }
            let avg = sum / Float(max(1, hiBin - loBin + 1))
            let energy = sqrt(peak * 0.72 + avg * 0.28) / Float(fftSize) * 18.0

            let pos = Double(b) / Double(bandCount - 1)
            let tiltBoost: Float
            if pos < 0.28 {
                tiltBoost = 0.92
            } else if pos < 0.68 {
                tiltBoost = Float(1.10 + (pos - 0.28) * 1.4)
            } else {
                tiltBoost = Float(1.66 + (pos - 0.68) * 2.6)
            }

            let db = 20.0 * log10f(max(1e-6, energy * tiltBoost))
            rawDB[b] = db
            frameSumDB += db
        }

        // Stabilized adaptive floor
        let meanDB = frameSumDB / Float(bandCount)
        let targetFloor = max(-44.0, min(-22.0, meanDB - 8.5))
        runningFloor = runningFloor * 0.96 + targetFloor * 0.04
        let ceiling: Float = runningFloor + 29.0

        var rawNorm = [CGFloat](repeating: 0.04, count: bandCount)
        for b in 0..<bandCount {
            let linear = max(0.0, min(1.0, (rawDB[b] - runningFloor) / max(10.0, ceiling - runningFloor)))
            let expanded = pow(Double(linear), 1.50)
            rawNorm[b] = CGFloat(max(0.04, min(1.0, expanded)))
        }

        // 3-tap spatial smoothing [0.22, 0.56, 0.22] for organic wave continuity
        var outBars = [CGFloat](repeating: 0.04, count: bandCount)
        for b in 0..<bandCount {
            let left = b > 0 ? rawNorm[b - 1] : rawNorm[b]
            let mid = rawNorm[b]
            let right = b < bandCount - 1 ? rawNorm[b + 1] : rawNorm[b]
            outBars[b] = left * 0.22 + mid * 0.56 + right * 0.22
        }
        return outBars
    }
}

/// Attaches a real-time 60fps MTAudioProcessingTap to an AVPlayerItem's audio track
final class AVPlayerSpectrumTap {
    private final class TapContext {
        let processor: RealTimeFFTProcessor
        var sampleRate: Double = 44100.0
        init(processor: RealTimeFFTProcessor) {
            self.processor = processor
        }
    }

    static func attach(to item: AVPlayerItem, onFrames: @escaping ([[CGFloat]]) -> Void) {
        Task {
            do {
                let tracks = try await item.asset.loadTracks(withMediaType: .audio)
                guard let audioTrack = tracks.first else { return }

                let ctx = TapContext(processor: RealTimeFFTProcessor(onFrames: onFrames))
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
                        let frames = Int(numberFramesOut.pointee)
                        guard frames > 0 else { return }

                        let storage = MTAudioProcessingTapGetStorage(tap)
                        let c = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()

                        let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                        if let first = abl.first, let mData = first.mData {
                            let floatPtr = mData.assumingMemoryBound(to: Float.self)
                            c.processor.processSamples(floatPtr, count: frames, sampleRate: c.sampleRate)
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
