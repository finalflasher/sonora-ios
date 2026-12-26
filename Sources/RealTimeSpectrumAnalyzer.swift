import Foundation
import AVFoundation
import MediaToolbox
import Accelerate
import SwiftUI

/// Isolated ObservableObject for 30fps spectrum bars so NowPlayingView NEVER re-renders during pull-down/swipes!
@MainActor
final class VisualizerModel: ObservableObject {
    @Published var bars: [CGFloat] = Array(repeating: 0.06, count: 36)
    @Published var isRealFFTActive: Bool = false

    func update(bars newBars: [CGFloat], realFFT: Bool) {
        self.isRealFFTActive = realFFT
        let n = min(self.bars.count, newBars.count)
        for i in 0..<n {
            // Fast attack, smooth studio-grade decay
            let cur = self.bars[i]
            let target = newBars[i]
            let alpha: CGFloat = target > cur ? 0.58 : 0.28
            self.bars[i] = cur + (target - cur) * alpha
        }
    }

    func reset() {
        isRealFFTActive = false
        bars = Array(repeating: 0.06, count: 36)
    }
}

/// Real-time 1024-point vDSP FFT analyzer (Left = Bass 30–250Hz, Center = Vocals 250Hz–4kHz, Right = Treble 4–16kHz)
final class RealTimeFFTProcessor {
    private let fftSize = 1024
    private let log2n: vDSP_Length = 10 // 2^10 = 1024
    private let bandCount = 36
    private var fftSetup: FFTSetup?
    private var window: [Float]
    private var realIn: [Float]
    private var imagIn: [Float]
    private var magnitudes: [Float]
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
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    func processSamples(_ ptr: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        // Cap UI emission to ~30fps (33ms) for buttery smooth visuals & zero main-thread pressure
        guard now - lastEmitTime >= 0.033 else { return }
        guard count >= 256, let setup = fftSetup else { return }
        lastEmitTime = now

        let n = min(count, fftSize)
        var windowed = [Float](repeating: 0, count: fftSize)
        for i in 0..<n {
            windowed[i] = ptr[i] * window[i]
        }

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

        // Logarithmic frequency mapping: 35 Hz (Bass left) -> 1000 Hz (Vocals center) -> 15000 Hz (Treble right)
        let sr = sampleRate > 8000 ? sampleRate : 44100.0
        let binHz = sr / Double(fftSize)
        let minFreq = 35.0
        let maxFreq = min(15500.0, sr * 0.46)
        let logMin = log10(minFreq)
        let logMax = log10(maxFreq)

        var outBars = [CGFloat](repeating: 0.06, count: bandCount)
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
            let energy = sqrt(avg * 0.65 + peak * 0.35) / Float(fftSize) * 16.0

            // Perceptual tilt compensation (music has naturally higher energy in bass than treble)
            let pos = Double(b) / Double(bandCount - 1)
            let tiltBoost: Float = Float(0.75 + pos * 1.45)
            let db = 20.0 * log10f(max(1e-6, energy * tiltBoost))
            // Map [-48 dB ... -4 dB] -> [0.06 ... 1.0]
            let norm = (db + 48.0) / 44.0
            outBars[b] = CGFloat(min(1.0, max(0.06, norm)))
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
                    AppLogger.shared.log(.stream, "Real-time vDSP FFT tap active (Bass->Vocals->Treble)")
                }
            } catch {
                // HLS streams don't expose direct AVAssetTrack; graceful fallback handled by AudioPlayerManager
            }
        }
    }
}
