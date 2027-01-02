import SwiftUI
import UIKit
import AVKit
import AVFoundation
import MediaPlayer

/// Non-observable reference coordinator between the thin drag wrapper (NowPlayingView)
/// and the heavy equatable player body (NowPlayingContentView) so per-frame `dismissDragY`
/// updates never re-evaluate backdrop, artwork, lyrics, dock, or sheets.
@MainActor
private final class NowPlayingDragGate {
    var isDraggingSlider: Bool = false
    var showVisualizerSheet: Bool = false
    var isLyricsMode: Bool = false
    var lyricsAtTop: Bool = true
    var isDismissDragging: Bool = false
    var onPerformDismiss: (() -> Void)?
    var onGrabberDragChanged: ((DragGesture.Value) -> Void)?
    var onGrabberDragEnded: ((DragGesture.Value) -> Void)?
    var onSwipeUpQueue: (() -> Void)?
    var onDragActiveChanged: ((Bool) -> Void)?

    func reset() {
        isDismissDragging = false
        lyricsAtTop = true
    }
}

struct NowPlayingView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var presentationID: Int = 0
    var presentationMetrics: PlayerPresentationMetrics? = nil
    var onDismiss: (() -> Void)? = nil

    enum BottomMode {
        case artwork
        case lyrics
    }

    @State private var dismissDragY: CGFloat = 0
    @State private var isDismissDragging: Bool = false
    @State private var dragGate = NowPlayingDragGate()

    private func performDismiss() {
        if isDismissDragging {
            isDismissDragging = false
            dragGate.isDismissDragging = false
            dragGate.onDragActiveChanged?(false)
        }
        if reduceMotion {
            dismissDragY = 0
        }
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private func handleDragChanged(_ val: DragGesture.Value, requireLyricsAtTop: Bool) {
        guard !dragGate.isDraggingSlider, !dragGate.showVisualizerSheet else { return }
        let dy = val.translation.height
        let dx = val.translation.width
        if !isDismissDragging {
            guard dy > 0 && abs(dy) > abs(dx) * 1.15 else { return }
            if requireLyricsAtTop && dragGate.isLyricsMode && !dragGate.lyricsAtTop { return }
            isDismissDragging = true
            dragGate.isDismissDragging = true
            dragGate.onDragActiveChanged?(true)
        }
        let clampedY = max(0, dy)
        dismissDragY = clampedY
        presentationMetrics?.update(dragProgress: min(1, clampedY / 320.0), ownerID: presentationID)
    }

    private func handleDragEnded(_ val: DragGesture.Value, requireLyricsAtTop: Bool) {
        guard !dragGate.isDraggingSlider else { return }
        let dy = val.translation.height
        let dx = val.translation.width
        let predictedY = val.predictedEndTranslation.height

        if isDismissDragging {
            isDismissDragging = false
            dragGate.isDismissDragging = false
            dragGate.onDragActiveChanged?(false)
            if dy > 110 || predictedY > 260 {
                performDismiss()
            } else {
                withAnimation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion)) {
                    dismissDragY = 0
                    presentationMetrics?.update(dragProgress: 0, ownerID: presentationID)
                }
            }
        } else if !requireLyricsAtTop || !dragGate.isLyricsMode {
            if dy < -60 && abs(dy) > abs(dx) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion)) {
                    dismissDragY = 0
                    presentationMetrics?.update(dragProgress: 0, ownerID: presentationID)
                }
                dragGate.onSwipeUpQueue?()
            } else if dismissDragY != 0 {
                withAnimation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion)) {
                    dismissDragY = 0
                    presentationMetrics?.update(dragProgress: 0, ownerID: presentationID)
                }
            }
        }
    }

    private func pullDownGesture(minimumDistance: CGFloat, requireLyricsAtTop: Bool) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
            .onChanged { handleDragChanged($0, requireLyricsAtTop: requireLyricsAtTop) }
            .onEnded { handleDragEnded($0, requireLyricsAtTop: requireLyricsAtTop) }
    }

    var body: some View {
        let dragCornerRadius: CGFloat = (dismissDragY > 1 && !reduceMotion) ? min(38, dismissDragY * 0.22) : 0

        NowPlayingContentView(dragGate: dragGate)
            .equatable()
            .mask {
                RoundedRectangle(cornerRadius: dragCornerRadius, style: .continuous)
                    .ignoresSafeArea()
            }
            .offset(y: dismissDragY)
            .simultaneousGesture(pullDownGesture(minimumDistance: 16, requireLyricsAtTop: true))
            .onAppear {
                dismissDragY = 0
                isDismissDragging = false
                presentationMetrics?.activate(ownerID: presentationID)
                dragGate.reset()
                dragGate.onPerformDismiss = { performDismiss() }
                dragGate.onGrabberDragChanged = { handleDragChanged($0, requireLyricsAtTop: false) }
                dragGate.onGrabberDragEnded = { handleDragEnded($0, requireLyricsAtTop: false) }
            }
            .onDisappear {
                if isDismissDragging {
                    isDismissDragging = false
                    dragGate.isDismissDragging = false
                    dragGate.onDragActiveChanged?(false)
                }
                presentationMetrics?.resetIfOwner(presentationID)
            }
    }
}

private struct NowPlayingContentView: View, Equatable {
    let dragGate: NowPlayingDragGate

    nonisolated static func == (lhs: NowPlayingContentView, rhs: NowPlayingContentView) -> Bool {
        lhs.dragGate === rhs.dragGate
    }

    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var mode: NowPlayingView.BottomMode = .artwork
    @State private var isDraggingSlider: Bool = false
    @State private var dragTime: TimeInterval = 0
    @State private var showPlaylistPicker: Bool = false
    @State private var showEQSheet: Bool = false
    @State private var showVisualizerSheet: Bool = false
    @State private var showQueueSheet: Bool = false
    @State private var showLyricShare: Bool = false
    @State private var showLogs: Bool = false
    @State private var showMoreSheet: Bool = false
    @State private var moreSheetHeight: CGFloat = 340
    @State private var visualizerSheetHeight: CGFloat = 410
    @State private var showArtistSheet: Bool = false
    @State private var showAlbumSheet: Bool = false
    @State private var lyricsAtTop: Bool = true
    @State private var visualizerOwnerID = UUID()

    private var accent: Color { player.accentColor }
    private var secondaryAccent: Color { player.secondaryAccentColor }
    private var track: Track? { player.currentTrack }

    private var shouldRunVisualizer: Bool {
        mode == .artwork && library.showAudioVisualizer && scenePhase == .active
    }

    private var modeTransition: AnyTransition {
        let outAnim = reduceMotion ? SonoraMotion.reduced : SonoraMotion.modeOut
        let inAnim = reduceMotion ? SonoraMotion.reducedIn : SonoraMotion.modeIn
        return .asymmetric(
            insertion: .opacity.animation(inAnim),
            removal: .opacity.animation(outAnim)
        )
    }

    private func grabberPullDownGesture(minimumDistance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
            .onChanged { dragGate.onGrabberDragChanged?($0) }
            .onEnded { dragGate.onGrabberDragEnded?($0) }
    }

    var body: some View {
        ZStack {
            // Solid opaque full-bleed base + cached GPU atmospheric backdrop from Frame 1
            BreathingMeshBackdrop(
                artworkURL: track?.highResArtworkURL,
                colors: player.dominantColors,
                bassLevel: player.bassLevel,
                oledBlack: library.oledBlackMode
            )

            VStack(spacing: 0) {
                // Clean Apple Music Top Grabber (dedicated 1:1 pull-down handle even when lyrics are scrolled)
                Color.clear
                    .frame(height: 28)
                    .overlay(
                        Capsule()
                            .fill(.white.opacity(0.34))
                            .frame(width: 38, height: 4.5)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { dragGate.onPerformDismiss?() }
                    .gesture(grabberPullDownGesture(minimumDistance: 6))

                if let track {
                    // Single ZStack with non-overlapping asymmetric opacity transitions prevents
                    // artwork-mode player controls from ever ghosting behind the lyrics panel.
                    ZStack {
                        switch mode {
                        case .artwork:
                            VStack(spacing: 0) {
                                artworkSection(track: track)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .compositingGroup()
                            .transition(modeTransition)
                        case .lyrics:
                            VStack(spacing: 0) {
                                compactHeader(track: track)
                                    .contentShape(Rectangle())
                                    .gesture(grabberPullDownGesture(minimumDistance: 8))
                                lyricsSection(track: track)
                                    .id("lyrics-\(track.id)")
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .compositingGroup()
                            .transition(modeTransition)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // 120fps Finger-Tracking Swipeable Liquid Glass Bottom Dock (Lyrics • AirPlay • Visualizer)
                    SwipeableNowPlayingDock(
                        mode: $mode,
                        visualizerActive: library.showAudioVisualizer,
                        accent: accent,
                        secondaryAccent: secondaryAccent,
                        onOpenVisualizer: { showVisualizerSheet = true }
                    )
                    .padding(.horizontal, 24)
                    .padding(.top, 6)

                    // Subtle Swipe-Up Cue for Up Next Queue (moved below player)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showQueueSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 10, weight: .bold))
                            Text("Up Next")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                            if player.queue.count > 1 {
                                Text("• \(player.queue.count)")
                                    .font(.system(size: 10, weight: .medium, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                        .foregroundStyle(.white.opacity(0.58))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Color.black
                .opacity(showVisualizerSheet ? (library.oledBlackMode ? 0.34 : 0.38) : 0)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .animation(SonoraMotion.resolve(SonoraMotion.gentle, reduceMotion: reduceMotion), value: showVisualizerSheet)
        }
        .onAppear {
            lyricsAtTop = true
            dragGate.lyricsAtTop = true
            dragGate.isLyricsMode = (mode == .lyrics)
            dragGate.isDraggingSlider = isDraggingSlider
            dragGate.showVisualizerSheet = showVisualizerSheet
            dragGate.onSwipeUpQueue = { showQueueSheet = true }
            let playerRef = player
            let libraryRef = library
            dragGate.onDragActiveChanged = { [weak playerRef, weak libraryRef] active in
                playerRef?.setDismissDragging(active)
                libraryRef?.downloadProgressStore.setInteractionPaused(active)
            }
            player.visualizer.sensitivity = library.visualizerSensitivity
            player.visualizer.smoothness = library.visualizerSmoothness
            player.setVisualizerVisible(shouldRunVisualizer, ownerID: visualizerOwnerID)
        }
        .onDisappear {
            player.setVisualizerVisible(false, ownerID: visualizerOwnerID)
            player.setDismissDragging(false)
            library.downloadProgressStore.setInteractionPaused(false)
        }
        .onChange(of: mode) { _, newMode in
            dragGate.isLyricsMode = (newMode == .lyrics)
            if newMode == .lyrics {
                lyricsAtTop = true
                dragGate.lyricsAtTop = true
            }
            player.setVisualizerVisible(shouldRunVisualizer, ownerID: visualizerOwnerID)
        }
        .onChange(of: library.showAudioVisualizer) { _, _ in
            player.setVisualizerVisible(shouldRunVisualizer, ownerID: visualizerOwnerID)
        }
        .onChange(of: scenePhase) { _, _ in
            player.setVisualizerVisible(shouldRunVisualizer, ownerID: visualizerOwnerID)
        }
        .onChange(of: isDraggingSlider) { _, dragging in
            dragGate.isDraggingSlider = dragging
        }
        .onChange(of: showVisualizerSheet) { _, open in
            dragGate.showVisualizerSheet = open
        }
        .onChange(of: lyricsAtTop) { _, atTop in
            dragGate.lyricsAtTop = atTop
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            lyricsAtTop = true
            dragGate.lyricsAtTop = true
        }
        .onChange(of: library.visualizerSensitivity) { _, newVal in
            player.visualizer.sensitivity = newVal
        }
        .onChange(of: library.visualizerSmoothness) { _, newVal in
            player.visualizer.smoothness = newVal
        }
        .sheet(isPresented: $showPlaylistPicker) {
            if let track {
                AddToPlaylistSheet(track: track)
                    .environmentObject(library)
                    .presentationDetents([.medium])
            }
        }
        .sheet(isPresented: $showEQSheet) {
            EqualizerSheetView()
                .environmentObject(player)
                .environmentObject(library)
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showVisualizerSheet) {
            let maxSheetH = max(340, UIScreen.main.bounds.height * 0.80)
            let fittedH = min(max(visualizerSheetHeight + 8, 300), maxSheetH)
            VisualizerSettingsSheetView()
                .environmentObject(player)
                .environmentObject(library)
                .onPreferenceChange(SheetContentHeightKey.self) { h in
                    if h > 120 && abs(h - visualizerSheetHeight) > 1 {
                        visualizerSheetHeight = h
                    }
                }
                .presentationDetents([.height(fittedH)])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
        }
        .sheet(isPresented: $showQueueSheet) {
            UpNextQueueSheetView(onDone: { showQueueSheet = false })
                .environmentObject(player)
                .environmentObject(library)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                .tint(accent)
        }
        .sheet(isPresented: $showLyricShare) {
            if let track {
                let rawLines: [String] = !player.syncedLyrics.isEmpty
                    ? player.syncedLyrics.map(\.text)
                    : (player.plainLyrics?.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? [])
                LyricCardShareView(track: track, lines: rawLines, palette: player.dominantColors)
            }
        }
        .sheet(isPresented: $showArtistSheet) {
            if let track {
                NavigationStack {
                    ArtistDetailView(artistName: track.artist, browseID: track.artistBrowseID)
                        .environmentObject(player)
                        .environmentObject(library)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showArtistSheet = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showAlbumSheet) {
            if let track {
                let albumItem = YTCollectionItem(
                    id: track.albumBrowseID ?? "",
                    title: track.album.isEmpty ? track.title : track.album,
                    subtitle: track.artist,
                    artworkURL: track.artworkURL,
                    isAlbum: true
                )
                NavigationStack {
                    YTCollectionDetailView(item: albumItem)
                        .environmentObject(player)
                        .environmentObject(library)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showAlbumSheet = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showLogs) {
            LogsView()
        }
        .sheet(isPresented: $showMoreSheet) {
            if let track {
                TrackActionsSheetView(
                    track: track,
                    accent: accent,
                    isDownloaded: library.isDownloaded(track.id),
                    fileSize: library.formattedFileSize(for: track.id),
                    oledBlackMode: library.oledBlackMode,
                    onArtist: {
                        showMoreSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showArtistSheet = true }
                    },
                    onAlbum: {
                        showMoreSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showAlbumSheet = true }
                    },
                    onEQ: {
                        showMoreSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showEQSheet = true }
                    },
                    onPlaylist: {
                        showMoreSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showPlaylistPicker = true }
                    },
                    onToggleDownload: {
                        if library.isDownloaded(track.id) {
                            library.removeDownload(track.id)
                        } else {
                            library.downloadTrack(track)
                        }
                        showMoreSheet = false
                    },
                    onLogs: {
                        showMoreSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showLogs = true }
                    }
                )
                .onPreferenceChange(SheetContentHeightKey.self) { h in
                    if h > 120 && abs(h - moreSheetHeight) > 1 {
                        moreSheetHeight = h
                    }
                }
                .presentationDetents([.height(min(max(moreSheetHeight, 220), max(280, UIScreen.main.bounds.height * 0.82)))])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
            }
        }
    }

    private func modePillButton(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(active ? accent : .white.opacity(0.58))
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(active ? accent.opacity(0.18) : Color.clear, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(active ? accent.opacity(0.32) : Color.clear, lineWidth: 0.6)
                )
        }
        .buttonStyle(.plain)
    }

    private func dockButton(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(active ? accent : .white.opacity(0.68))
                .frame(width: 42, height: 36)
                .background(active ? accent.opacity(0.16) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func artworkSection(track: Track) -> some View {
        Spacer(minLength: 4)

        BeatReactiveArtworkView(
            url: track.highResArtworkURL,
            isPlaying: player.isPlaying,
            bassLevel: player.bassLevel,
            spectrumBars: player.spectrumBars,
            accentColor: accent,
            secondaryColor: secondaryAccent
        )
        .overlay(alignment: .bottom) {
            if library.showAudioVisualizer {
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        AudioSpectrumVisualizerView(
                            visualizer: player.visualizer,
                            isPlaying: player.isPlaying,
                            accent: accent,
                            secondaryAccent: secondaryAccent,
                            barCount: library.visualizerBarCount,
                            opacityLevel: library.visualizerOpacity
                        )
                        .frame(height: geo.size.height * library.visualizerHeightFraction)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .scaleEffect(player.isPlaying ? 1.0 : 0.87)
                .animation(.spring(response: 0.42, dampingFraction: 0.80), value: player.isPlaying)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)

        Spacer(minLength: 10)

        // SponsorBlock Toast Notice
        if let notice = player.sponsorSkipNotice {
            Label(notice, systemImage: "forward.end.alt.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, 6)
                .transition(.opacity.combined(with: .scale))
        }

        // Track Title + Tappable Artist + Two-Way Synced Thumbs Up/Down + Download Ring + Menu
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Button {
                        showArtistSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(track.artist)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(accent.opacity(0.88))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                // Thumbs Down (Dislike) — clearly filled & tinted when active
                let isDisliked = library.isDisliked(track.id)
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    library.toggleDislike(track)
                } label: {
                    Image(systemName: isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isDisliked ? Color.red : .white.opacity(0.85))
                        .frame(width: 34, height: 34)
                        .background {
                            Circle()
                                .fill(.ultraThinMaterial)
                                .overlay(Circle().fill(isDisliked ? Color.red.opacity(0.24) : Color.clear))
                        }
                        .overlay(
                            Circle()
                                .stroke(isDisliked ? Color.red.opacity(0.75) : .white.opacity(0.14), lineWidth: isDisliked ? 1.1 : 0.6)
                        )
                        .scaleEffect(isDisliked && !reduceMotion ? 1.06 : 1.0)
                        .animation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion), value: isDisliked)
                        .frame(width: 40, height: SonoraMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel(isDisliked ? "Remove Dislike" : "Dislike")

                // Thumbs Up (Like) — clearly pressed/filled & glowing when liked
                let isLiked = library.isFavorite(track.id)
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    library.toggleFavorite(track)
                } label: {
                    Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isLiked ? accent : .white.opacity(0.9))
                        .frame(width: 34, height: 34)
                        .background {
                            Circle()
                                .fill(.ultraThinMaterial)
                                .overlay(Circle().fill(isLiked ? accent.opacity(0.28) : Color.clear))
                        }
                        .overlay(
                            Circle()
                                .stroke(isLiked ? accent.opacity(0.82) : .white.opacity(0.14), lineWidth: isLiked ? 1.15 : 0.6)
                        )
                        .shadow(color: isLiked ? accent.opacity(0.45) : .clear, radius: 8)
                        .scaleEffect(isLiked && !reduceMotion ? 1.08 : 1.0)
                        .animation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion), value: isLiked)
                        .frame(width: 40, height: SonoraMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel(isLiked ? "Unlike" : "Like")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showMoreSheet = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.14), lineWidth: 0.6))
                        .frame(width: 40, height: SonoraMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel("More Options")
            }

            // Live Download Progress Pill (% + Downloaded MB / Total MB) — isolated leaf observer
            if library.downloadingIDs.contains(track.id) {
                NowPlayingDownloadPillView(
                    tracker: library.downloadProgressStore.tracker(for: track.id),
                    accent: accent
                )
            }
        }
        .padding(.horizontal, 24)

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
            .padding(.top, 6)
        }

        Spacer(minLength: 8)

        // Custom Haptic Expanding Scrub Bar with SponsorBlock Markers
        VStack(spacing: 8) {
            let maxDur = max(player.duration, 1)
            HapticScrubBar(
                currentTime: isDraggingSlider ? dragTime : player.currentTime,
                duration: maxDur,
                segments: player.sponsorSegments,
                accent: accent,
                hapticsEnabled: library.scrubHapticsEnabled,
                isDragging: $isDraggingSlider,
                onChanged: { newT in
                    dragTime = newT
                },
                onEnded: { finalT in
                    player.seek(to: finalT)
                }
            )
            .frame(height: 22)

            HStack(spacing: 8) {
                Text(formatTime(isDraggingSlider ? dragTime : player.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    AudioQualityPill(
                        quality: player.audioQuality,
                        isLoading: player.isLoadingStream,
                        accent: accent
                    )

                    if player.sleepTimerOption != .off {
                        Image(systemName: "moon.zzz.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(accent)
                            .frame(minWidth: SonoraMetrics.badgeMinHeight, minHeight: SonoraMetrics.badgeMinHeight)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(
                                Circle()
                                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                            )
                            .accessibilityLabel("Sleep timer active")
                    }
                }

                Spacer(minLength: 4)

                let remaining = max(0, maxDur - (isDraggingSlider ? dragTime : player.currentTime))
                Text("-\(formatTime(remaining))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, SonoraMetrics.playerMargin)

        Spacer(minLength: 10)

        // Refined Minimalist Transport Controls
        HStack(spacing: 48) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel("Previous Track")

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.togglePlayPause()
            } label: {
                if player.isLoadingStream {
                    ProgressView()
                        .tint(accent)
                        .scaleEffect(1.25)
                        .frame(width: 64, height: 64)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(accent)
                        .offset(x: player.isPlaying ? 0 : 2)
                        .frame(width: 64, height: 64)
                        .contentShape(Rectangle())
                        .shadow(color: accent.opacity(0.32), radius: 16, y: 4)
                }
            }
            .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel("Next Track")
        }

        // Direct Playback Mode Controls (Shuffle • Radio Mix • Repeat)
        HStack(spacing: 12) {
            // Shuffle
            let shuffleOn = player.isShuffleEnabled
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.isShuffleEnabled.toggle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(shuffleOn ? accent : .white.opacity(0.75))
                    .frame(width: 48, height: 36)
                    .background {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(shuffleOn ? accent.opacity(0.22) : Color.clear))
                    }
                    .overlay(
                        Capsule()
                            .stroke(shuffleOn ? accent.opacity(0.72) : .white.opacity(0.14), lineWidth: shuffleOn ? 1.0 : 0.6)
                    )
            }
            .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.94))
            .accessibilityLabel("Shuffle")

            // Radio Mix
            let radioOn = player.isRadioMixActive
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.startRadioMix()
            } label: {
                HStack(spacing: 6) {
                    if player.isLoadingRadioMix {
                        ProgressView()
                            .tint(accent)
                            .scaleEffect(0.72)
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text("Radio Mix")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                }
                .foregroundStyle(radioOn ? accent : .white.opacity(0.85))
                .padding(.horizontal, 18)
                .frame(height: 36)
                .background {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(radioOn ? accent.opacity(0.22) : Color.clear))
                }
                .overlay(
                    Capsule()
                        .stroke(radioOn ? accent.opacity(0.72) : .white.opacity(0.14), lineWidth: radioOn ? 1.0 : 0.6)
                )
            }
            .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.94))
            .disabled(player.isLoadingRadioMix)
            .accessibilityLabel("Radio Mix")

            // Repeat (off -> all -> one)
            let repeatOn = player.repeatMode != .off
            let repeatIcon = player.repeatMode == .one ? "repeat.1" : "repeat"
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.cycleRepeatMode()
            } label: {
                Image(systemName: repeatIcon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(repeatOn ? accent : .white.opacity(0.75))
                    .frame(width: 48, height: 36)
                    .background {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(repeatOn ? accent.opacity(0.22) : Color.clear))
                    }
                    .overlay(
                        Capsule()
                            .stroke(repeatOn ? accent.opacity(0.72) : .white.opacity(0.14), lineWidth: repeatOn ? 1.0 : 0.6)
                    )
            }
            .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.94))
            .accessibilityLabel(player.repeatMode == .off ? "Repeat Off" : (player.repeatMode == .all ? "Repeat All" : "Repeat One"))
        }
        .animation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion), value: player.isShuffleEnabled)
        .animation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion), value: player.isRadioMixActive)
        .animation(SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion), value: player.repeatMode)
        .padding(.top, 12)

        Spacer(minLength: 8)

        MinimalVolumeBar(accent: accent, hapticsEnabled: library.scrubHapticsEnabled)
            .padding(.horizontal, SonoraMetrics.playerMargin)

        Spacer(minLength: 8)
    }

    private func compactHeader(track: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 10)
                .frame(width: 50, height: 50)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(track.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer()

            if mode == .lyrics && (!player.syncedLyrics.isEmpty || !(player.plainLyrics ?? "").isEmpty) {
                Button {
                    showLyricShare = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
        .padding(.horizontal, SonoraMetrics.playerMargin)
        .padding(.vertical, 8)
    }

    private func lyricsSection(track: Track) -> some View {
        Group {
            if player.isLoadingLyrics {
                Spacer()
                ProgressView("Loading Lyrics...")
                    .tint(.white)
                Spacer()
            } else if !player.syncedLyrics.isEmpty {
                SyncedLyricsScrollView(
                    dragGate: dragGate,
                    trackID: track.id,
                    lines: player.syncedLyrics,
                    activeIdx: (mode == .lyrics && scenePhase == .active) ? activeLyricIndex : nil,
                    isActiveVisible: mode == .lyrics && scenePhase == .active,
                    lyricsSource: player.lyricsSource,
                    lyricSyncOffset: $player.lyricSyncOffset,
                    accent: accent,
                    reduceMotion: reduceMotion,
                    lyricsAtTop: $lyricsAtTop,
                    onSeek: { t in player.seek(to: t) }
                )
            } else if let plain = player.plainLyrics, !plain.isEmpty {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        GeometryReader { topGeo in
                            Color.clear.preference(
                                key: LyricsScrollTopOffsetKey.self,
                                value: topGeo.frame(in: .named("lyricsScroll")).minY
                            )
                        }
                        .frame(height: 0)

                        Text(plain)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .lineSpacing(8)
                            .padding(26)
                    }
                }
                .coordinateSpace(name: "lyricsScroll")
                .onPreferenceChange(LyricsScrollTopOffsetKey.self) { minY in
                    guard !dragGate.isDismissDragging else { return }
                    let atTop = minY >= -8
                    if lyricsAtTop != atTop {
                        lyricsAtTop = atTop
                    }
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
        return player.syncedLyrics.lastIndex { $0.time <= player.currentTime + player.lyricSyncOffset + 0.12 }
    }

    private func formatTime(_ sec: TimeInterval) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Unique positional+track identity for Up Next rows so duplicate track IDs
/// in user queues / Radio Mix never corrupt UICollectionView cell reuse or diffing.
private struct QueueRowEntry: Identifiable {
    let index: Int
    let track: Track
    var id: String { "\(index)-\(track.id)" }
}

/// Equatable leaf row so 5 Hz playback time ticks skip unchanged rows while
/// track/current-index/queue/accent mutations repaint immediately with opaque cells.
private struct UpNextQueueRowView: View, Equatable {
    let track: Track
    let isCurrent: Bool
    let accent: Color

    nonisolated static func == (lhs: UpNextQueueRowView, rhs: UpNextQueueRowView) -> Bool {
        lhs.track.id == rhs.track.id &&
        lhs.track.title == rhs.track.title &&
        lhs.track.artist == rhs.track.artist &&
        lhs.track.highResArtworkURL == rhs.track.highResArtworkURL &&
        lhs.isCurrent == rhs.isCurrent &&
        lhs.accent == rhs.accent
    }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 8)
                .frame(width: 44, height: 44)
                .id(track.id)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.subheadline.weight(isCurrent ? .bold : .regular))
                    .foregroundStyle(isCurrent ? accent : .white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if isCurrent {
                Image(systemName: "waveform")
                    .foregroundStyle(accent)
            }
        }
    }
}

/// Standalone Up Next sheet decoupled from NowPlayingContentView with opaque rows,
/// clipped scroll bounds, unique positional+track IDs, and initial scroll to current track.
private struct UpNextQueueSheetView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    let onDone: () -> Void

    private var sheetBg: Color {
        library.oledBlackMode ? Color.black : Color(red: 0.05, green: 0.05, blue: 0.07)
    }

    private var entries: [QueueRowEntry] {
        player.queue.enumerated().map { QueueRowEntry(index: $0.offset, track: $0.element) }
    }

    var body: some View {
        let accent = player.accentColor
        let bg = sheetBg

        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button {
                        player.isShuffleEnabled.toggle()
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(player.isShuffleEnabled ? Color.white : Color.white.opacity(0.14), in: Capsule())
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
                            .padding(.vertical, 9)
                            .background(player.repeatMode != .off ? Color.white : Color.white.opacity(0.14), in: Capsule())
                            .foregroundStyle(player.repeatMode != .off ? .black : .white)
                    }

                    Button {
                        library.autoplayEnabled.toggle()
                    } label: {
                        Label("Autoplay", systemImage: "infinity")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(library.autoplayEnabled ? Color.white : Color.white.opacity(0.14), in: Capsule())
                            .foregroundStyle(library.autoplayEnabled ? .black : .white)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .background(bg)
                .zIndex(1)

                ScrollViewReader { proxy in
                    List {
                        ForEach(entries) { entry in
                            UpNextQueueRowView(
                                track: entry.track,
                                isCurrent: entry.index == player.currentIndex,
                                accent: accent
                            )
                            .equatable()
                            .id(entry.id)
                            .listRowBackground(bg)
                            .listRowSeparatorTint(.white.opacity(0.08))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                player.jumpToQueueIndex(entry.index)
                            }
                        }
                        .onDelete { offsets in
                            player.removeFromQueue(at: offsets)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(bg)
                    .clipped()
                    .onAppear {
                        if player.queue.indices.contains(player.currentIndex) {
                            let targetID = "\(player.currentIndex)-\(player.queue[player.currentIndex].id)"
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                    }
                }
            }
            .background(bg.ignoresSafeArea())
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onDone() }
                        .foregroundStyle(accent)
                }
            }
        }
    }
}

struct HapticScrubBar: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let segments: [SponsorSegment]
    let accent: Color
    let hapticsEnabled: Bool
    @Binding var isDragging: Bool
    let onChanged: (TimeInterval) -> Void
    let onEnded: (TimeInterval) -> Void

    @State private var lastHapticStep: Int = -1

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let progress = min(1.0, max(0.0, currentTime / max(duration, 1)))
            let barHeight: CGFloat = isDragging ? 9.5 : 4.5

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.18))
                    .frame(height: barHeight)

                // SponsorBlock markers
                ForEach(segments) { seg in
                    let sx = CGFloat(min(1.0, max(0.0, seg.start / max(duration, 1)))) * width
                    let ex = CGFloat(min(1.0, max(0.0, seg.end / max(duration, 1)))) * width
                    Capsule()
                        .fill(Color.yellow.opacity(0.55))
                        .frame(width: max(4, ex - sx), height: barHeight)
                        .offset(x: sx)
                }

                Capsule()
                    .fill(accent)
                    .frame(width: max(barHeight, CGFloat(progress) * width), height: barHeight)
                    .shadow(color: isDragging ? accent.opacity(0.45) : .clear, radius: 6)
            }
            .frame(maxHeight: .infinity)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isDragging)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let ratio = Double(max(0, min(width, drag.location.x)) / width)
                        let step = Int(ratio * 50) // Crisp haptic tick every 2%
                        if !isDragging {
                            isDragging = true
                            lastHapticStep = step
                            if hapticsEnabled {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                        } else if step != lastHapticStep {
                            lastHapticStep = step
                            if hapticsEnabled {
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                        }
                        onChanged(ratio * duration)
                    }
                    .onEnded { drag in
                        let ratio = Double(max(0, min(width, drag.location.x)) / width)
                        let finalT = ratio * duration
                        isDragging = false
                        lastHapticStep = -1
                        if hapticsEnabled {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                        onEnded(finalT)
                    }
            )
        }
    }
}

struct AirPlayPickerButton: UIViewRepresentable {
    var accentColor: Color = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.activeTintColor = UIColor(accentColor)
        picker.tintColor = UIColor.white.withAlphaComponent(0.68)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.activeTintColor = UIColor(accentColor)
    }
}

/// 120fps Finger-Tracking Swipeable Liquid Glass Bottom Dock (Lyrics • AirPlay • Visualizer)
/// EQ & Download live in the Track Options sheet (ellipsis) with zero duplication; Queue lives below (Up Next).
struct SwipeableNowPlayingDock: View {
    @Binding var mode: NowPlayingView.BottomMode
    let visualizerActive: Bool
    let accent: Color
    let secondaryAccent: Color
    let onOpenVisualizer: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDraggingPill: Bool = false
    @State private var dragX: CGFloat = 0
    @State private var hoveredIdx: Int = -1
    @State private var lastHapticIdx: Int = -1

    private var isLyricsOpen: Bool { mode == .lyrics }

    private var activeIndex: Int? {
        switch mode {
        case .lyrics: return 0
        case .artwork: return nil
        }
    }

    var body: some View {
        let dockAnim = SonoraMotion.resolve(SonoraMotion.snappy, reduceMotion: reduceMotion)

        GeometryReader { geo in
            let pad: CGFloat = 5
            let innerW = max(1, geo.size.width - pad * 2)
            let slotCount: Int = isLyricsOpen ? 2 : 3
            let maxIdx: Int = slotCount - 1
            let slotW = innerW / CGFloat(slotCount)
            let indicatorIdx: Int? = isDraggingPill
                ? (hoveredIdx >= 0 ? min(hoveredIdx, maxIdx) : activeIndex)
                : activeIndex
            let indicatorX: CGFloat = {
                if isDraggingPill {
                    return pad + min(max(0, dragX - slotW / 2), innerW - slotW)
                }
                guard let idx = indicatorIdx else { return pad }
                return pad + CGFloat(min(idx, maxIdx)) * slotW
            }()

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule()
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.24), .white.opacity(0.06)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(color: .black.opacity(0.32), radius: 14, y: 6)

                if indicatorIdx != nil || isDraggingPill {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(0.34), secondaryAccent.opacity(0.18)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            Capsule()
                                .stroke(accent.opacity(0.48), lineWidth: 0.8)
                        )
                        .frame(width: slotW, height: geo.size.height - pad * 2)
                        .scaleEffect(x: isDraggingPill ? 1.07 : 1.0, y: isDraggingPill ? 1.08 : 1.0)
                        .offset(x: indicatorX)
                        .animation(
                            isDraggingPill
                                ? .interactiveSpring(response: 0.14, dampingFraction: 0.86)
                                : dockAnim,
                            value: indicatorX
                        )
                        .animation(dockAnim, value: slotW)
                        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isDraggingPill)
                }

                let threeSlotW = innerW / 3.0

                dockIcon("quote.bubble", active: isDraggingPill ? hoveredIdx == 0 : isLyricsOpen)
                    .frame(width: slotW, height: geo.size.height)
                    .offset(x: pad)
                    .animation(dockAnim, value: isLyricsOpen)

                AirPlayPickerButton(accentColor: accent)
                    .frame(width: slotW, height: geo.size.height)
                    .offset(x: pad + slotW)
                    .animation(dockAnim, value: isLyricsOpen)

                dockIcon("waveform.path", active: isDraggingPill ? hoveredIdx == 2 : visualizerActive)
                    .frame(width: threeSlotW, height: geo.size.height)
                    .scaleEffect(isLyricsOpen && !reduceMotion ? 0.68 : 1.0)
                    .opacity(isLyricsOpen ? 0 : 1)
                    .offset(x: pad + threeSlotW * 2 + (isLyricsOpen && !reduceMotion ? 10 : 0))
                    .allowsHitTesting(!isLyricsOpen)
                    .accessibilityHidden(isLyricsOpen)
                    .animation(dockAnim, value: isLyricsOpen)
            }
            .contentShape(Capsule())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in
                        let localX = min(max(0, val.location.x - pad), innerW)
                        let idx = min(maxIdx, max(0, Int(localX / slotW)))
                        if abs(val.translation.width) > 6 || idx != 1 {
                            isDraggingPill = true
                            dragX = localX
                            if idx != lastHapticIdx {
                                lastHapticIdx = idx
                                hoveredIdx = idx
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                        }
                    }
                    .onEnded { val in
                        let localX = min(max(0, val.location.x - pad), innerW)
                        let idx = min(maxIdx, max(0, Int(localX / slotW)))
                        let wasSwipe = abs(val.translation.width) > 12
                        isDraggingPill = false
                        hoveredIdx = -1
                        lastHapticIdx = -1
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()

                        switch idx {
                        case 0:
                            withAnimation(dockAnim) {
                                mode = wasSwipe ? .lyrics : (mode == .lyrics ? .artwork : .lyrics)
                            }
                        case 2:
                            if !isLyricsOpen {
                                onOpenVisualizer()
                            }
                        default:
                            break
                        }
                    }
            )
        }
        .frame(height: 50)
    }

    private func dockIcon(_ name: String, active: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: active ? .semibold : .medium))
            .foregroundStyle(active ? accent : .white.opacity(0.72))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }
}

/// Buttery-smooth Apple Music-style volume bar synced to both hardware volume buttons & touch scrubbing
struct MinimalVolumeBar: View {
    let accent: Color
    let hapticsEnabled: Bool

    @State private var volume: Float = AVAudioSession.sharedInstance().outputVolume
    @State private var isDragging: Bool = false
    @State private var lastTick: Int = -1
    @State private var volumeObserver: NSKeyValueObservation?
    @State private var notifObserver: NSObjectProtocol?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: volume <= 0.01 ? "speaker.slash.fill" : "speaker.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 14)

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let barH: CGFloat = isDragging ? 8.5 : 4.5
                let fillW = max(barH, CGFloat(min(1, max(0, volume))) * width)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.16))
                        .frame(height: barH)

                    Capsule()
                        .fill(isDragging ? accent : .white.opacity(0.88))
                        .frame(width: fillW, height: barH)
                }
                .frame(maxHeight: .infinity)
                .animation(.spring(response: 0.22, dampingFraction: 0.84), value: isDragging)
                .animation(isDragging ? nil : .spring(response: 0.22, dampingFraction: 0.88), value: volume)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let ratio = Float(max(0, min(width, drag.location.x)) / width)
                            let step = Int(ratio * 24)
                            if !isDragging {
                                isDragging = true
                                lastTick = step
                            } else if step != lastTick {
                                lastTick = step
                                if hapticsEnabled {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                }
                            }
                            volume = ratio
                            SystemVolumeBridge.setVolume(ratio)
                        }
                        .onEnded { _ in
                            isDragging = false
                            lastTick = -1
                        }
                )
            }
            .frame(height: 22)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 16)
        }
        .onAppear {
            SystemVolumeBridge.ensureMounted()
            volume = AVAudioSession.sharedInstance().outputVolume
            volumeObserver = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { _, change in
                if let newVal = change.newValue {
                    Task { @MainActor in
                        if !isDragging {
                            withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                                volume = newVal
                            }
                        }
                    }
                }
            }
            notifObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name("AVSystemController_SystemVolumeDidChangeNotification"),
                object: nil,
                queue: .main
            ) { note in
                if let v = note.userInfo?["AVSystemController_AudioVolumeNotificationParameter"] as? Float {
                    Task { @MainActor in
                        if !isDragging {
                            withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                                volume = v
                            }
                        }
                    }
                }
            }
        }
        .onDisappear {
            volumeObserver?.invalidate()
            volumeObserver = nil
            if let obs = notifObserver {
                NotificationCenter.default.removeObserver(obs)
                notifObserver = nil
            }
        }
    }
}

private enum SystemVolumeBridge {
    private static let hiddenVolumeView: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 10, height: 10))
        v.alpha = 0.0001
        v.isUserInteractionEnabled = false
        return v
    }()

    static func ensureMounted() {
        DispatchQueue.main.async {
            guard hiddenVolumeView.superview == nil else { return }
            if let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
               let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                window.addSubview(hiddenVolumeView)
            }
        }
    }

    static func setVolume(_ value: Float) {
        DispatchQueue.main.async {
            ensureMounted()
            if let slider = hiddenVolumeView.subviews.first(where: { $0 is UISlider }) as? UISlider {
                slider.setValue(min(1, max(0, value)), animated: false)
                slider.sendActions(for: .touchUpInside)
            }
        }
    }
}

/// Rock-solid Apple Music–style bottom action sheet — ZERO Liquid Glass vibrancy strobing over the visualizer!
private struct TrackActionsSheetView: View {
    let track: Track
    let accent: Color
    let isDownloaded: Bool
    let fileSize: String?
    let oledBlackMode: Bool
    let onArtist: () -> Void
    let onAlbum: () -> Void
    let onEQ: () -> Void
    let onPlaylist: () -> Void
    let onToggleDownload: () -> Void
    let onLogs: () -> Void

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 10)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(track.artist)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer()
                    if let fileSize {
                        Text(fileSize)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(accent.opacity(0.16), in: Capsule())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 14)

                Divider().overlay(.white.opacity(0.10))

                VStack(spacing: 2) {
                    actionRow("Go to Artist", icon: "music.mic", tint: .white, action: onArtist)
                    if !track.album.isEmpty || track.albumBrowseID != nil {
                        actionRow("Go to Album", icon: "square.stack", tint: .white, action: onAlbum)
                    }
                    actionRow("Audio Engine, EQ & Sleep Timer", icon: "slider.vertical.3", tint: accent, action: onEQ)
                    actionRow("Add to Playlist", icon: "music.note.list", tint: .white, action: onPlaylist)
                    actionRow(
                        isDownloaded ? "Remove Download" : "Download Offline (320 kbps)",
                        icon: isDownloaded ? "trash" : "arrow.down.circle",
                        tint: isDownloaded ? .red : .white,
                        action: onToggleDownload
                    )
                    actionRow("View Live Logs", icon: "terminal", tint: .white.opacity(0.85), action: onLogs)
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 14)
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: SheetContentHeightKey.self, value: geo.size.height)
                }
            )
        }
        .scrollBounceBehavior(.basedOnSize)
        .background((oledBlackMode ? Color.black : Color(red: 0.08, green: 0.08, blue: 0.10)).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func actionRow(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24)
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(tint == .red ? .red : .white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.28))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: SonoraMetrics.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(SonoraPressButtonStyle())
    }
}


/// Live Real-Time Visualizer Settings Sheet — floats cleanly below artwork so you watch every slider update at 60fps!
struct VisualizerSettingsSheetView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) var dismiss

    private var accent: Color { player.accentColor }
    private var secondary: Color { player.secondaryAccentColor }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "waveform.path")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(accent)
                            .frame(width: 30, height: 30)
                            .background(accent.opacity(0.18), in: Circle())
                        Text("Live Visualizer")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .truncationMode(.tail)
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 8)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        library.resetVisualizerDefaults()
                    } label: {
                        Text("Reset")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.11), in: Capsule())
                            .frame(minHeight: SonoraMetrics.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)

                    Toggle("Live Visualizer", isOn: $library.showAudioVisualizer)
                        .labelsHidden()
                        .tint(accent)
                        .fixedSize()
                }
                .frame(minHeight: SonoraMetrics.minTapTarget)
                .padding(.top, 22)

                Divider()
                    .overlay(.white.opacity(0.10))

                VStack(spacing: 14) {
                    liveSliderRow(
                        title: "Sensitivity",
                        valueText: String(format: "%.2fx", library.visualizerSensitivity),
                        value: $library.visualizerSensitivity,
                        range: 0.10...1.90,
                        step: 0.05
                    )

                    liveSliderRow(
                        title: "Smoothness",
                        valueText: "\(Int((library.visualizerSmoothness * 100).rounded()))%",
                        value: $library.visualizerSmoothness,
                        range: 0.53...1.27,
                        step: 0.01
                    )

                    liveSliderRow(
                        title: "Height",
                        valueText: "\(Int((library.visualizerHeightFraction * 100).rounded()))%",
                        value: $library.visualizerHeightFraction,
                        range: 0.55...1.15,
                        step: 0.01
                    )

                    liveSliderRow(
                        title: "Opacity",
                        valueText: "\(Int((library.visualizerOpacity * 100).rounded()))%",
                        value: $library.visualizerOpacity,
                        range: 0.24...0.98,
                        step: 0.01
                    )

                    liveSliderRow(
                        title: "Bars",
                        valueText: "\(library.visualizerBarCount)",
                        value: Binding(
                            get: { Double(library.visualizerBarCount) },
                            set: { library.visualizerBarCount = Int($0.rounded()) }
                        ),
                        range: 38...74,
                        step: 2
                    )
                }
                .disabled(!library.showAudioVisualizer)
                .opacity(library.showAudioVisualizer ? 1.0 : 0.42)
            }
            .padding(.horizontal, SonoraMetrics.pageMargin)
            .padding(.bottom, 20)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: SheetContentHeightKey.self, value: geo.size.height)
                }
            )
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(
            (library.oledBlackMode ? Color.black : Color(red: 0.06, green: 0.06, blue: 0.08))
                .ignoresSafeArea()
        )
    }

    private func liveSliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Text(valueText)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Slider(value: value, in: range, step: step)
                .tint(accent)
                .frame(minHeight: 30)
        }
        .frame(minHeight: SonoraMetrics.minTapTarget)
    }
}

private struct SheetContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

// MARK: - Live Audio Quality Indicator Pill
private struct AudioQualityPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let quality: AudioQualityInfo
    let isLoading: Bool
    let accent: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "waveform")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(quality.isKnown ? accent.opacity(0.92) : .white.opacity(0.45))

            Text(quality.displayText)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(quality.isKnown ? 0.90 : (isLoading ? 0.55 : 0.48)))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(reduceMotion ? .opacity : .numericText())
        }
        .padding(.horizontal, SonoraMetrics.badgeHorizontalPadding)
        .padding(.vertical, 3)
        .frame(minWidth: SonoraMetrics.badgeMinWidth, minHeight: SonoraMetrics.badgeMinHeight)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.white.opacity(quality.isKnown ? 0.16 : 0.10), lineWidth: 0.5)
        )
        .animation(SonoraMotion.resolve(SonoraMotion.gentle, reduceMotion: reduceMotion), value: quality)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(quality.accessibilityText)
    }
}

/// Dedicated synced-lyrics scroll container:
/// - Mounted ONLY while `mode == .lyrics` and `NowPlayingView` is open (zero background resources when closed).
/// - Hard-gated on `isActiveVisible` (`mode == .lyrics && scenePhase == .active`) so backgrounding performs zero scroll work.
/// - Performs an instant non-animated `scrollTo` in a disabled-animation `Transaction` on first appearance,
///   track change, async lyrics arrival, and foreground resume — keeping opacity hidden until positioned so
///   Line 1 never flashes and there is zero visible catch-up scroll from the top.
private struct SyncedLyricsScrollView: View {
    let dragGate: NowPlayingDragGate
    let trackID: String
    let lines: [SyncedLyricLine]
    let activeIdx: Int?
    let isActiveVisible: Bool
    let lyricsSource: String?
    @Binding var lyricSyncOffset: TimeInterval
    let accent: Color
    let reduceMotion: Bool
    @Binding var lyricsAtTop: Bool
    let onSeek: (TimeInterval) -> Void

    @State private var hasPositionedInitial: Bool = false

    private var initialTargetIndex: Int {
        if let idx = activeIdx, lines.indices.contains(idx) {
            return idx
        }
        return 0
    }

    private func scrollInstantly(proxy: ScrollViewProxy, to index: Int) {
        guard lines.indices.contains(index) else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            proxy.scrollTo(lines[index].id, anchor: .center)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    GeometryReader { topGeo in
                        Color.clear.preference(
                            key: LyricsScrollTopOffsetKey.self,
                            value: topGeo.frame(in: .named("lyricsScroll")).minY
                        )
                    }
                    .frame(height: 0)

                    ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                        let isActive = idx == activeIdx
                        Text(line.text)
                            .font(.system(size: isActive ? 28 : 23, weight: .bold, design: .rounded))
                            .foregroundStyle(isActive ? .white : .white.opacity(0.35))
                            .scaleEffect(isActive && !reduceMotion ? 1.03 : 1.0, anchor: .leading)
                            .animation(
                                hasPositionedInitial
                                    ? SonoraMotion.resolve(.easeOut(duration: 0.25), reduceMotion: reduceMotion)
                                    : nil,
                                value: isActive
                            )
                            .id(line.id)
                            .onTapGesture {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onSeek(line.time)
                            }
                    }

                    // Subtle source + live sync nudge bar at bottom of synced lyrics
                    HStack(spacing: 10) {
                        if let src = lyricsSource {
                            Text(src)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                lyricSyncOffset = max(-3.0, lyricSyncOffset - 0.25)
                            } label: {
                                Text("-0.25s")
                                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.85))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                lyricSyncOffset = 0
                            } label: {
                                Text(lyricSyncOffset == 0 ? "Sync" : String(format: "%+.2fs", lyricSyncOffset))
                                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(lyricSyncOffset == 0 ? .white.opacity(0.65) : accent)
                            }
                            .buttonStyle(.plain)

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                lyricSyncOffset = min(3.0, lyricSyncOffset + 0.25)
                            } label: {
                                Text("+0.25s")
                                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.85))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 16)
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 36)
            }
            .coordinateSpace(name: "lyricsScroll")
            .opacity(hasPositionedInitial ? 1 : 0)
            .onPreferenceChange(LyricsScrollTopOffsetKey.self) { minY in
                guard isActiveVisible, !dragGate.isDismissDragging else { return }
                let atTop = minY >= -8
                if lyricsAtTop != atTop {
                    lyricsAtTop = atTop
                }
            }
            .onAppear {
                if isActiveVisible {
                    scrollInstantly(proxy: proxy, to: initialTargetIndex)
                }
                hasPositionedInitial = true
            }
            .onChange(of: trackID) { _, _ in
                guard isActiveVisible else { return }
                hasPositionedInitial = false
                scrollInstantly(proxy: proxy, to: initialTargetIndex)
                hasPositionedInitial = true
            }
            .onChange(of: lines.first?.id) { _, _ in
                guard isActiveVisible else { return }
                scrollInstantly(proxy: proxy, to: initialTargetIndex)
                hasPositionedInitial = true
            }
            .onChange(of: isActiveVisible) { _, visible in
                guard visible else { return }
                scrollInstantly(proxy: proxy, to: initialTargetIndex)
                hasPositionedInitial = true
            }
            .onChange(of: activeIdx) { _, newIdx in
                guard isActiveVisible, hasPositionedInitial else { return }
                if let i = newIdx, lines.indices.contains(i) {
                    withAnimation(SonoraMotion.resolve(.easeInOut(duration: 0.35), reduceMotion: reduceMotion)) {
                        proxy.scrollTo(lines[i].id, anchor: .center)
                    }
                }
            }
        }
    }
}

private struct LyricsScrollTopOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}


/// Isolated leaf view for Now Playing download progress pill — only this view re-renders on progress ticks.
private struct NowPlayingDownloadPillView: View {
    @ObservedObject var tracker: TrackDownloadProgress
    let accent: Color

    var body: some View {
        let prog = tracker.progress
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(accent)
            Text(prog.totalBytes > 0
                 ? "Downloading \(prog.percentInt)% • \(prog.formattedMB)"
                 : (prog.downloadedBytes > 0 ? "Downloading • \(prog.formattedMB)" : "Preparing 320 kbps download..."))
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.92))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(accent.opacity(0.35), lineWidth: 0.7))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
