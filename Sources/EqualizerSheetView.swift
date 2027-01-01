import SwiftUI

struct EqualizerSheetView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let bandLabels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    private var accent: Color { player.accentColor }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    // Active Output Device Profile Pill
                    HStack(spacing: 8) {
                        Image(systemName: library.activeAudioDeviceIcon)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                        Text(library.activeAudioDeviceName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        Spacer(minLength: 8)
                        Text("Per-Device EQ")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(.white.opacity(0.10), lineWidth: 0.7)
                    )

                    // Dolby / JamesDSP Smart Engine Header Card
                    VStack(spacing: 12) {
                        Toggle(isOn: $library.dolbyLimiterEnabled) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Image(systemName: "waveform.badge.magnifyingglass")
                                        .foregroundStyle(accent)
                                    Text("Dolby Smart Limiter & Auto-Preamp")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text("Dynamic headroom & soft-knee peak limiting — zero speaker clipping at high EQ")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tint(accent)
                        .onChange(of: library.dolbyLimiterEnabled) { _, _ in
                            player.applyDSPSettings()
                        }
                    }
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(library.dolbyLimiterEnabled ? accent.opacity(0.35) : .white.opacity(0.08), lineWidth: 0.8)
                    )

                    // Smart EQ Presets
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Smart EQ Presets")
                            .font(.headline)
                            .foregroundStyle(.white)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(EQPreset.allCases) { preset in
                                    let active = library.eqPreset == preset
                                    Button {
                                        withAnimation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion)) {
                                            library.eqPreset = preset
                                            if preset != .custom {
                                                library.eqBandGains = preset.gains
                                            }
                                        }
                                        player.applyDSPSettings()
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    } label: {
                                        Text(preset.rawValue)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                            .foregroundStyle(active ? .black : .white)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .background(active ? accent : Color.white.opacity(0.12), in: Capsule())
                                    }
                                    .buttonStyle(SonoraPressButtonStyle())
                                }
                            }
                        }
                    }

                    // 10-Band Graphic Equalizer
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("10-Band Equalizer")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Spacer()
                            Button("Reset") {
                                withAnimation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion)) {
                                    library.resetCurrentDeviceEQProfile()
                                    library.slowedEnabled = false
                                    library.reverbEnabled = false
                                }
                                player.applyDSPSettings()
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(accent.opacity(0.14), in: Capsule())
                            .buttonStyle(SonoraPressButtonStyle())
                        }

                        HStack(spacing: 4) {
                            ForEach(0..<10, id: \.self) { idx in
                                VStack(spacing: 6) {
                                    Text(String(format: "%+.0f", library.eqBandGains[idx]))
                                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.78))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.72)

                                    VerticalEQSlider(
                                        value: Binding(
                                            get: { Double(library.eqBandGains[idx]) },
                                            set: { newVal in
                                                library.eqBandGains[idx] = Float(newVal)
                                                library.eqPreset = .custom
                                                player.applyDSPSettings()
                                            }
                                        ),
                                        range: -12...12,
                                        accent: accent
                                    )
                                    .frame(height: 140)

                                    Text(bandLabels[idx])
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.72)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 8)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }

                    // Bass Boost + Separate Slowed + Separate Reverb + Crossfade
                    VStack(spacing: 14) {
                        // Bass Boost
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("Bass Boost", systemImage: "speaker.wave.3.fill")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("+\(String(format: "%.1f", library.bassBoostAmount)) dB")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(accent)
                            }
                            Slider(value: $library.bassBoostAmount, in: 0...8, step: 0.5)
                                .tint(accent)
                                .onChange(of: library.bassBoostAmount) { _, _ in
                                    player.applyDSPSettings()
                                }
                        }

                        Divider().overlay(.white.opacity(0.1))

                        // Separate Slowed (Speed / Pitch) Toggle + Slider
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(isOn: $library.slowedEnabled) {
                                HStack {
                                    Label("Slowed / Speed", systemImage: "tortoise.fill")
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    if library.slowedEnabled {
                                        Text(String(format: "%.2fx", library.playbackSpeed))
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(accent)
                                    }
                                }
                            }
                            .tint(accent)
                            .onChange(of: library.slowedEnabled) { _, _ in
                                player.applyDSPSettings()
                            }

                            if library.slowedEnabled {
                                HStack(spacing: 10) {
                                    Text("0.65x")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Slider(value: $library.playbackSpeed, in: 0.65...1.25, step: 0.01)
                                        .tint(accent)
                                        .onChange(of: library.playbackSpeed) { _, _ in
                                            player.applyDSPSettings()
                                        }
                                    Text("1.25x")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Divider().overlay(.white.opacity(0.1))

                        // Separate Reverb Toggle + Slider
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(isOn: $library.reverbEnabled) {
                                HStack {
                                    Label("Hall Reverb", systemImage: "sparkles")
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    if library.reverbEnabled {
                                        Text("\(Int(library.reverbAmount))%")
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(accent)
                                    }
                                }
                            }
                            .tint(accent)
                            .onChange(of: library.reverbEnabled) { _, _ in
                                player.applyDSPSettings()
                            }

                            if library.reverbEnabled {
                                HStack(spacing: 10) {
                                    Text("0%")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Slider(value: $library.reverbAmount, in: 0...80, step: 1)
                                        .tint(accent)
                                        .onChange(of: library.reverbAmount) { _, _ in
                                            player.applyDSPSettings()
                                        }
                                    Text("80%")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Divider().overlay(.white.opacity(0.1))

                        // Crossfade
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("Crossfade", systemImage: "waveform.path.ecg")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(library.crossfadeSeconds == 0 ? "Off (Gapless)" : "\(Int(library.crossfadeSeconds))s")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(accent)
                            }
                            Slider(value: $library.crossfadeSeconds, in: 0...10, step: 1)
                                .tint(accent)
                            Text("Current track keeps playing uninterrupted until next track is ready, then overlaps smoothly.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: SonoraMetrics.sheetCardRadius, style: .continuous))
                    .animation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion), value: library.slowedEnabled)
                    .animation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion), value: library.reverbEnabled)

                    // Sleep Timer
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Sleep Timer", systemImage: "moon.zzz.fill")
                                .font(.headline)
                            Spacer()
                            if player.sleepTimerOption != .off {
                                Text(sleepBadgeText)
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(accent)
                            }
                        }

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 95), spacing: 8)], spacing: 8) {
                            ForEach(SleepTimerOption.allCases) { opt in
                                let active = player.sleepTimerOption == opt
                                Button {
                                    player.setSleepTimer(opt)
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                } label: {
                                    Text(opt.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(active ? accent : Color.white.opacity(0.10), in: Capsule())
                                        .foregroundStyle(active ? .black : .white)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .padding(SonoraMetrics.pageMargin)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(SonoraSurface.sheetBackground(oledBlack: library.oledBlackMode).ignoresSafeArea())
            .navigationTitle("Audio Engine & EQ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(accent)
        .onAppear {
            player.syncEQProfileForCurrentRoute(applyToEngine: true)
        }
    }

    private var sleepBadgeText: String {
        if player.sleepTimerOption == .endOfTrack { return "End of Track" }
        let s = Int(player.sleepRemainingSeconds)
        return String(format: "%d:%02d left", s / 60, s % 60)
    }
}

private struct VerticalEQSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let norm = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let yPos = h * (1.0 - CGFloat(norm))

            ZStack(alignment: .top) {
                Capsule()
                    .fill(.white.opacity(0.14))
                    .frame(width: 5)

                // Center zero tick
                Rectangle()
                    .fill(.white.opacity(0.35))
                    .frame(width: 12, height: 1)
                    .offset(y: h * 0.5)

                Capsule()
                    .fill(accent)
                    .frame(width: 5, height: max(4, h - yPos))
                    .offset(y: yPos)

                Circle()
                    .fill(.white)
                    .frame(width: 14, height: 14)
                    .shadow(color: accent.opacity(0.6), radius: 4)
                    .offset(y: max(0, min(h - 14, yPos - 7)))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let ratio = 1.0 - Double(max(0, min(h, drag.location.y)) / h)
                        let raw = range.lowerBound + ratio * (range.upperBound - range.lowerBound)
                        value = (raw * 2).rounded() / 2.0
                    }
            )
        }
    }
}
