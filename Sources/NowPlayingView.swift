import SwiftUI
import AVKit
import MediaPlayer

struct NowPlayingView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) var dismiss

    enum BottomMode {
        case artwork
        case lyrics
        case queue
    }

    @State private var mode: BottomMode = .artwork
    @State private var isDraggingSlider: Bool = false
    @State private var dragTime: TimeInterval = 0
    @State private var showPlaylistPicker: Bool = false
    @State private var showLogs: Bool = false

    private var track: Track? { player.currentTrack }

    var body: some View {
        VStack(spacing: 0) {
            // Drag handle pill
            Capsule()
                .fill(.white.opacity(0.32))
                .frame(width: 40, height: 5)
                .padding(.top, 12)
                .padding(.bottom, 10)

            if let track {
                switch mode {
                case .artwork:
                    artworkSection(track: track)
                case .lyrics:
                    compactHeader(track: track)
                    lyricsSection
                case .queue:
                    compactHeader(track: track)
                    queueSection
                }

                // Bottom Apple Music mode bar (Lyrics • AirPlay • Queue)
                HStack {
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                            mode = (mode == .lyrics) ? .artwork : .lyrics
                        }
                    } label: {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(mode == .lyrics ? .black : .white.opacity(0.78))
                            .padding(10)
                            .background(
                                mode == .lyrics ? Color.white : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }

                    Spacer()

                    AirPlayPickerButton()
                        .frame(width: 42, height: 42)

                    Spacer()

                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                            mode = (mode == .queue) ? .artwork : .queue
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(mode == .queue ? .black : .white.opacity(0.78))
                            .padding(10)
                            .background(
                                mode == .queue ? Color.white : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }
                }
                .padding(.horizontal, 42)
                .padding(.top, 8)
                .padding(.bottom, 22)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            DynamicArtworkBackdrop(artworkURL: track?.highResArtworkURL)
        }
        .sheet(isPresented: $showPlaylistPicker) {
            if let track {
                AddToPlaylistSheet(track: track)
                    .environmentObject(library)
                    .presentationDetents([.medium])
            }
        }
        .sheet(isPresented: $showLogs) {
            LogsView()
        }
    }

    @ViewBuilder
    private func artworkSection(track: Track) -> some View {
        Spacer(minLength: 8)

        ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 16)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 330, maxHeight: 330)
            .padding(.horizontal, player.isPlaying ? 24 : 44)
            .shadow(color: .black.opacity(player.isPlaying ? 0.52 : 0.30), radius: player.isPlaying ? 26 : 12, y: player.isPlaying ? 14 : 6)
            .animation(.spring(response: 0.42, dampingFraction: 0.72), value: player.isPlaying)

        Spacer(minLength: 14)

        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(track.artist)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: library.isFavorite(track.id) ? "star.fill" : "star")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.16), in: Circle())
            }

            Menu {
                Button {
                    showPlaylistPicker = true
                } label: {
                    Label("Add to Playlist", systemImage: "music.note.list")
                }

                if library.isDownloaded(track.id) {
                    Button(role: .destructive) {
                        library.removeDownload(track.id)
                    } label: {
                        Label("Remove Download", systemImage: "trash")
                    }
                } else {
                    Button {
                        library.downloadTrack(track)
                    } label: {
                        Label("Download Offline", systemImage: "arrow.down.circle")
                    }
                }

                Divider()

                Button {
                    showLogs = true
                } label: {
                    Label("View Live Logs", systemImage: "terminal")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.16), in: Circle())
            }
        }
        .padding(.horizontal, 26)

        if let err = player.errorMessage {
            HStack(spacing: 12) {
                Button {
                    player.play(track: track, in: player.queue)
                } label: {
                    Text(err)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.yellow)
                }

                Button {
                    showLogs = true
                } label: {
                    Label("Logs", systemImage: "terminal")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.18), in: Capsule())
                }
            }
            .padding(.top, 8)
        }

        VStack(spacing: 6) {
            let maxDur = max(player.duration, 1)
            Slider(
                value: Binding(
                    get: { isDraggingSlider ? dragTime : player.currentTime },
                    set: { newVal in
                        isDraggingSlider = true
                        dragTime = newVal
                    }
                ),
                in: 0...maxDur,
                onEditingChanged: { editing in
                    if !editing {
                        player.seek(to: dragTime)
                        isDraggingSlider = false
                    }
                }
            )
            .tint(.white)

            HStack {
                Text(formatTime(isDraggingSlider ? dragTime : player.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.65))

                Spacer()

                Text(player.qualityBadge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.14), in: Capsule())

                Spacer()

                let remaining = max(0, maxDur - (isDraggingSlider ? dragTime : player.currentTime))
                Text("-\(formatTime(remaining))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 16)

        HStack(spacing: 48) {
            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
            }

            Button {
                player.togglePlayPause()
            } label: {
                if player.isLoadingStream {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.3)
                        .frame(width: 54, height: 54)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                }
            }

            Button {
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .padding(.top, 20)

        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
            SystemVolumeSlider()
                .frame(height: 28)
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(.horizontal, 26)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    private func compactHeader(track: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 8)
                .frame(width: 52, height: 52)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }

            Spacer()

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.white.opacity(0.16), in: Circle())
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
    }

    private var lyricsSection: some View {
        Group {
            if player.isLoadingLyrics {
                Spacer()
                ProgressView("Loading Lyrics...")
                    .tint(.white)
                Spacer()
            } else if !player.syncedLyrics.isEmpty {
                let activeIdx = activeLyricIndex
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(Array(player.syncedLyrics.enumerated()), id: \.element.id) { idx, line in
                                let isActive = idx == activeIdx
                                Text(line.text)
                                    .font(.system(size: isActive ? 27 : 23, weight: .bold))
                                    .foregroundStyle(isActive ? .white : .white.opacity(0.36))
                                    .scaleEffect(isActive ? 1.02 : 1.0, anchor: .leading)
                                    .animation(.easeOut(duration: 0.25), value: isActive)
                                    .id(line.id)
                                    .onTapGesture {
                                        player.seek(to: line.time)
                                    }
                            }
                        }
                        .padding(.horizontal, 26)
                        .padding(.vertical, 36)
                    }
                    .onChange(of: activeIdx) { _, newIdx in
                        if let i = newIdx, player.syncedLyrics.indices.contains(i) {
                            withAnimation(.easeInOut(duration: 0.35)) {
                                proxy.scrollTo(player.syncedLyrics[i].id, anchor: .center)
                            }
                        }
                    }
                }
            } else if let plain = player.plainLyrics, !plain.isEmpty {
                ScrollView(showsIndicators: false) {
                    Text(plain)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineSpacing(8)
                        .padding(26)
                }
            } else {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "quote.bubble")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.45))
                    Text("Lyrics unavailable for this track")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
            }
        }
    }

    private var activeLyricIndex: Int? {
        guard !player.syncedLyrics.isEmpty else { return nil }
        return player.syncedLyrics.lastIndex { $0.time <= player.currentTime + 0.35 }
    }

    private var queueSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    player.isShuffleEnabled.toggle()
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(player.isShuffleEnabled ? Color.white : Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(player.isShuffleEnabled ? .black : .white)
                }

                Button {
                    player.cycleRepeatMode()
                } label: {
                    let icon = player.repeatMode == .one ? "repeat.1" : "repeat"
                    let label = player.repeatMode == .off ? "Repeat" : (player.repeatMode == .all ? "Repeat All" : "Repeat One")
                    Label(label, systemImage: icon)
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(player.repeatMode != .off ? Color.white : Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(player.repeatMode != .off ? .black : .white)
                }

                Button {
                    library.autoplayEnabled.toggle()
                } label: {
                    Label("Autoplay", systemImage: "infinity")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(library.autoplayEnabled ? Color.white : Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(library.autoplayEnabled ? .black : .white)
                }
            }
            .padding(.horizontal, 22)

            List {
                ForEach(Array(player.queue.enumerated()), id: \.element.id) { idx, item in
                    HStack(spacing: 12) {
                        ArtworkImageView(url: item.highResArtworkURL, cornerRadius: 6)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(idx == player.currentIndex ? .bold : .regular))
                                .foregroundStyle(idx == player.currentIndex ? Color(red: 0.98, green: 0.18, blue: 0.28) : .white)
                                .lineLimit(1)
                            Text(item.artist)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                        Spacer()
                        if idx == player.currentIndex {
                            Image(systemName: "waveform")
                                .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
                        }
                    }
                    .listRowBackground(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        player.jumpToQueueIndex(idx)
                    }
                }
                .onDelete { offsets in
                    player.removeFromQueue(at: offsets)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func formatTime(_ sec: TimeInterval) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct AirPlayPickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.activeTintColor = UIColor(red: 0.98, green: 0.18, blue: 0.28, alpha: 1)
        picker.tintColor = UIColor.white.withAlphaComponent(0.8)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.tintColor = .white
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
