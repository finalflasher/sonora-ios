import Foundation
import AVFoundation
import MediaToolbox
import Accelerate
import SwiftUI

/// Isolated ObservableObject for 30fps spectrum bars so NowPlayingView NEVER re-renders during pull-down/swipes!
@MainActor
final class VisualizerModel: ObservableObject {
    @Published var bars: [CGFloat] = Array(repeating: 0.04, count: 40)
    @Published var isRealFFTActive: Bool = false

    func update(bars newBars: [CGFloat], realFFT: Bool) {
        self.isRealFFTActive = realFFT
        let n = min(self.bars.count, newBars.count)
        for i in 0..<n {
            // Snappy punchy attack, clean fast decay so bass/vocals/treble never blend flat
            let cur = self.bars[i]
            let target = newBars[i]
            let alpha: CGFloat = target > cur ? 0.80 : 0.36
            self.bars[i] = cur + (target - cur) * alpha
        }
    }

    func reset() {
        isRealFFTActive = false
        bars = Array(repeating: 0.04, count: 40)
    }
}

/// Studio-grade 2048-point vDSP FFT analyzer with high-contrast band separation:
/// Left = Sub-Bass & Bass (32–220 Hz), Center = Vocals & Mids (220 Hz–3.8 kHz), Right = Treble & Air (3.8–15.5 kHz)
final class RealTimeFFTProcessor {
    private let fftSize = 2048
    private let log2n: vDSP_Length = 11 // 2^11 = 2048 (21.5 Hz bin resolution for crisp bass separation)
    private let bandCount = 40
    private var fftSetup: FFTSetup?
    private var window: [Float]
    private var realIn: [Float]
    private var imagIn: [Float]
    private var magnitudes: [Float]
    private var sampleRing: [Float]
    private var ringCount: Int = 0
    private var runningFloor: Float = -38.0
    private var lastEmitTime: CFAbsoluteTime = 0
    private let onSpectrum: ([CGFloat]) -> Void

    init(onSpectrum: @escaping ([CGFloat]) -> Void) {
        self.onSpectrum = onSpectrum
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

        // Accumulate into 2048-sample sliding ring buffer so 1024-frame callbacks still yield full 2048-pt FFT
        if count >= fftSize {
            let start = count - fftSize
            for i in 0..<fftSize { sampleRing[i] = ptr[start + i] }
            ringCount = fftSize
        } else {
            let shift = min(count, fftSize)
            if shift < fftSize {
                sampleRing.withUnsafeMutableBufferPointer { buf in
                    memmove(buf.baseAddress!, buf.baseAddress!.advanced(by: shift), (fftSize - shift) * MemoryLayout<Float>.size)
                }
            }
            let offset = fftSize - shift
            for i in 0..<shift { sampleRing[offset + i] = ptr[i] }
            ringCount = min(fftSize, ringCount + shift)
        }

        let now = CFAbsoluteTimeGetCurrent()
        // Cap UI emission to ~30fps (33ms)
        guard ringCount >= 1024, now - lastEmitTime >= 0.033 else { return }
        lastEmitTime = now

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

        let sr = sampleRate > 8000 ? sampleRate : 44100.0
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
            // Peak-dominant energy so individual kicks, vocal formants, and hi-hats pop sharply
            let energy = sqrt(peak * 0.78 + avg * 0.22) / Float(fftSize) * 18.0

            // Perceptual weighting: crisp sub-bass punch + balanced vocal presence + lively treble sparkle
            let pos = Double(b) / Double(bandCount - 1)
            let tiltBoost: Float
            if pos < 0.28 {
                tiltBoost = 0.92 // Bass
            } else if pos < 0.68 {
                tiltBoost = Float(1.10 + (pos - 0.28) * 1.4) // Vocals & Mids
            } else {
                tiltBoost = Float(1.66 + (pos - 0.68) * 2.6) // Treble & Hi-hats
            }

            let db = 20.0 * log10f(max(1e-6, energy * tiltBoost))
            rawDB[b] = db
            frameSumDB += db
        }

        // Dynamic adaptive noise floor prevents quiet background energy from lifting all bars together
        let meanDB = frameSumDB / Float(bandCount)
        let targetFloor = max(-44.0, min(-22.0, meanDB - 8.5))
        runningFloor = runningFloor * 0.88 + targetFloor * 0.12
        let ceiling: Float = runningFloor + 28.0

        var outBars = [CGFloat](repeating: 0.04, count: bandCount)
        for b in 0..<bandCount {
            let linear = max(0.0, min(1.0, (rawDB[b] - runningFloor) / max(10.0, ceiling - runningFloor)))
            // High-contrast gamma expansion (pow 2.15) makes bass kicks, vocals & treble visibly jump!
            let expanded = pow(Double(linear), 2.15)
            outBars[b] = CGFloat(max(0.04, min(1.0, expanded)))
        }

        onSpectrum(outBars)
    }
}

/// Attaches a real-time MTAudioProcessingTap to an AVPlayerItem's audio track (works on JioSaavn 320kbps M4A & direct YouTube M4A)
final class AVPlayerSpectrumTap {
    private final class TapContext {
        let processor: RealTimeFFTProcessor
        var sampleRate: Double = 44100.0
        init(processor: RealTimeFFTProcessor) {
            self.processor = processor
        }
    }

    static func attach(to item: AVPlayerItem, onSpectrum: @escaping ([CGFloat]) -> Void) {
        Task {
            do {
                let tracks = try await item.asset.loadTracks(withMediaType: .audio)
                guard let audioTrack = tracks.first else { return }

                let ctx = TapContext(processor: RealTimeFFTProcessor(onSpectrum: onSpectrum))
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
                    AppLogger.shared.log(.stream, "Real-time 2048-pt vDSP FFT tap active (Bass->Vocals->Treble)")
                }
            } catch {
                // HLS streams don't expose direct AVAssetTrack; graceful fallback handled by AudioPlayerManager
            }
        }
    }
}
