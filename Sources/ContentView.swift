import SwiftUI
import UIKit

/// Isolated presentation drag progress observed ONLY by `PlayerBackingScrimView`
/// so 120fps swipe-down updates never re-evaluate `ContentView`, tabs, or mini player.
@MainActor
final class PlayerPresentationMetrics: ObservableObject {
    @Published var dragProgress: CGFloat = 0
    private var activeOwnerID: Int = 0

    func activate(ownerID: Int) {
        activeOwnerID = ownerID
        if dragProgress != 0 { dragProgress = 0 }
    }

    func update(dragProgress value: CGFloat, ownerID: Int) {
        guard ownerID == activeOwnerID else { return }
        dragProgress = value
    }

    func resetIfOwner(_ ownerID: Int) {
        guard ownerID == activeOwnerID else { return }
        if dragProgress != 0 { dragProgress = 0 }
    }
}

private struct PlayerBackingScrimView: View {
    let showNowPlaying: Bool
    let reduceMotion: Bool
    @ObservedObject var metrics: PlayerPresentationMetrics

    var body: some View {
        let clampedProgress = min(1, max(0, metrics.dragProgress))
        let targetOpacity: Double = showNowPlaying ? max(0, 0.58 * (1.0 - Double(clampedProgress))) : 0

        Color.black
            .opacity(targetOpacity)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .animation(SonoraMotion.resolve(SonoraMotion.playerPresent, reduceMotion: reduceMotion), value: showNowPlaying)
    }
}

struct ContentView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @State private var selectedTab: Int = 0
    @State private var showNowPlaying: Bool = false
    @State private var playerPresentationID: Int = 0
    @StateObject private var playerPresentationMetrics = PlayerPresentationMetrics()
    @Namespace private var tabPillNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            // Behind-player layer stays at exact identity (scale 1, offset 0, radius 0, opacity 1)
            // across present, drag, snap-back, flick-dismiss, and rapid reopen — never leaves a stale transform.
            ZStack(alignment: .bottom) {
                // Keep all 3 tabs alive to preserve scroll & NavigationStack state
                ZStack {
                    HomeView()
                        .opacity(selectedTab == 0 ? 1 : 0)
                        .allowsHitTesting(selectedTab == 0)

                    LibraryView()
                        .opacity(selectedTab == 1 ? 1 : 0)
                        .allowsHitTesting(selectedTab == 1)

                    SearchView()
                        .opacity(selectedTab == 2 ? 1 : 0)
                        .allowsHitTesting(selectedTab == 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(SonoraMotion.resolve(SonoraMotion.gentle, reduceMotion: reduceMotion), value: selectedTab)
                .background(SonoraSurface.canvasBackground(oledBlack: library.oledBlackMode).ignoresSafeArea())

                // Floating Liquid Glass Stack: Swipeable MiniPlayer + 3-Tab Pill Bar
                VStack(spacing: 10) {
                    if let track = player.currentTrack {
                        SwipeableMiniPlayerBar(track: track) {
                            playerPresentationID &+= 1
                            playerPresentationMetrics.activate(ownerID: playerPresentationID)
                            withAnimation(SonoraMotion.resolve(SonoraMotion.playerPresent, reduceMotion: reduceMotion)) {
                                showNowPlaying = true
                            }
                        }
                        .padding(.horizontal, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    FloatingLiquidTabBar(selectedTab: $selectedTab, namespace: tabPillNS)
                        .padding(.horizontal, 38)
                }
                .padding(.bottom, 6)
                .animation(SonoraMotion.resolve(SonoraMotion.smooth, reduceMotion: reduceMotion), value: player.currentTrack?.id)
            }
            .allowsHitTesting(!showNowPlaying)
            .accessibilityHidden(showNowPlaying)
            .zIndex(0)

            // Isolated drag-linked backing dim scrim (updates at 120fps without re-evaluating ContentView)
            PlayerBackingScrimView(
                showNowPlaying: showNowPlaying,
                reduceMotion: reduceMotion,
                metrics: playerPresentationMetrics
            )
            .zIndex(9)

            if showNowPlaying {
                NowPlayingView(
                    presentationID: playerPresentationID,
                    presentationMetrics: playerPresentationMetrics,
                    onDismiss: {
                        withAnimation(SonoraMotion.resolve(SonoraMotion.playerPresent, reduceMotion: reduceMotion)) {
                            showNowPlaying = false
                        }
                    }
                )
                .id(playerPresentationID)
                .environmentObject(player)
                .environmentObject(library)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                .zIndex(10)
            }
        }
    }
}

struct FloatingLiquidTabBar: View {
    @EnvironmentObject var player: AudioPlayerManager
    @Binding var selectedTab: Int
    var namespace: Namespace.ID

    @State private var isDragging: Bool = false
    @State private var dragX: CGFloat = 0
    @State private var hoveredTab: Int = 0
    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)
    private let mediumHaptic = UIImpactFeedbackGenerator(style: .medium)

    private let items: [(tag: Int, title: String, icon: String)] = [
        (0, "Home", "house.fill"),
        (1, "Library", "square.stack.fill"),
        (2, "Search", "magnifyingglass")
    ]

    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = 5
            let innerWidth = max(1, geo.size.width - inset * 2)
            let slotWidth = innerWidth / CGFloat(items.count)
            let activeIndex = isDragging ? hoveredTab : selectedTab
            let targetX = CGFloat(selectedTab) * slotWidth
            let lensX = isDragging ? min(max(0, dragX - slotWidth * 0.5), innerWidth - slotWidth) : targetX

            ZStack(alignment: .leading) {
                // Liquid Glass sliding lens bubble (stretches subtly while swiping at 120fps)
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        player.accentColor.opacity(isDragging ? 0.28 : 0.18),
                                        player.secondaryAccentColor.opacity(isDragging ? 0.18 : 0.10)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    )
                    .overlay(
                        Capsule()
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        .white.opacity(isDragging ? 0.48 : 0.30),
                                        .white.opacity(0.06)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                    )
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                    .frame(width: slotWidth, height: geo.size.height - inset * 2)
                    .scaleEffect(x: isDragging ? 1.06 : 1.0, y: isDragging ? 1.08 : 1.0)
                    .offset(x: inset + lensX)
                    .animation(
                        isDragging
                            ? .interactiveSpring(response: 0.14, dampingFraction: 0.86)
                            : .spring(response: 0.34, dampingFraction: 0.78),
                        value: lensX
                    )
                    .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isDragging)

                HStack(spacing: 0) {
                    ForEach(items, id: \.tag) { item in
                        let isSelected = activeIndex == item.tag
                        VStack(spacing: 2) {
                            Image(systemName: item.icon)
                                .font(.system(size: 16, weight: isSelected ? .semibold : .medium))
                            Text(item.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium, design: .rounded))
                        }
                        .foregroundStyle(isSelected ? player.accentColor : .white.opacity(0.55))
                        .frame(width: slotWidth, height: geo.size.height - inset * 2)
                        .scaleEffect(isSelected && isDragging ? 1.06 : 1.0)
                        .animation(.easeOut(duration: 0.14), value: activeIndex)
                    }
                }
                .padding(.horizontal, inset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.22), .white.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
            .shadow(color: .black.opacity(0.55), radius: 20, y: 10)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let localX = min(max(0, value.location.x - inset), innerWidth)
                        let idx = min(items.count - 1, max(0, Int(localX / slotWidth)))
                        if !isDragging {
                            isDragging = true
                            hoveredTab = idx
                        } else if idx != hoveredTab {
                            hoveredTab = idx
                            lightHaptic.impactOccurred()
                        }
                        dragX = localX
                    }
                    .onEnded { value in
                        let localX = min(max(0, value.location.x - inset), innerWidth)
                        let finalIdx = min(items.count - 1, max(0, Int(localX / slotWidth)))
                        let changed = (finalIdx != selectedTab)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                            selectedTab = finalIdx
                            isDragging = false
                        }
                        if changed {
                            mediumHaptic.impactOccurred()
                        }
                    }
            )
        }
        .frame(height: 54)
    }
}

struct SwipeableMiniPlayerBar: View {
    @EnvironmentObject var player: AudioPlayerManager
    let track: Track
    let onTap: () -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var swipeDirection: CGFloat = 1
    @State private var didCrossThreshold = false

    private var progressRatio: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, player.currentTime / player.duration)))
    }

    var body: some View {
        let accent = player.accentColor

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Animated track identity: clipped to its leading slot so horizontal track-change
                // transitions never slide over the Play/Pause or Next buttons or outside the bar.
                ZStack(alignment: .leading) {
                    HStack(spacing: 12) {
                        ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 10)
                            .frame(width: 44, height: 44)
                            .shadow(color: accent.opacity(0.35), radius: 6, y: 2)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Text(track.artist)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                    }
                    .id(track.id)
                    .transition(.asymmetric(
                        insertion: .move(edge: swipeDirection > 0 ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: swipeDirection > 0 ? .leading : .trailing).combined(with: .opacity)
                    ))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()

                if player.isLoadingStream {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.85)
                        .padding(.horizontal, 6)
                } else {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .contentTransition(.symbolEffect(.replace))
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: SonoraMetrics.minTapTarget, height: SonoraMetrics.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.92))
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    swipeDirection = 1
                    player.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: SonoraMetrics.minTapTarget, height: SonoraMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SonoraPressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel("Next Track")
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)

            // Micro live progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule()
                        .fill(accent)
                        .frame(width: max(2, geo.size.width * progressRatio))
                }
            }
            .frame(height: 2.5)
            .padding(.horizontal, 14)
            .padding(.bottom, 4)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [accent.opacity(0.28), .white.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
        )
        .shadow(color: .black.opacity(0.48), radius: 16, y: 6)
        .offset(x: dragOffset)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: track.id)
        .animation(.easeInOut(duration: 0.25), value: player.isPlaying)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .gesture(
            DragGesture(minimumDistance: 14)
                .onChanged { val in
                    guard abs(val.translation.width) > abs(val.translation.height) else { return }
                    // Finger-follow with gentle rubber-banding past 90pt.
                    let dx = val.translation.width
                    dragOffset = abs(dx) <= 90 ? dx * 0.85 : (dx > 0 ? 1 : -1) * (76.5 + (abs(dx) - 90) * 0.25)
                    if abs(dx) > 55, !didCrossThreshold {
                        didCrossThreshold = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } else if abs(dx) <= 55 {
                        didCrossThreshold = false
                    }
                }
                .onEnded { val in
                    let dx = val.translation.width
                    let predicted = val.predictedEndTranslation.width
                    didCrossThreshold = false
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                        dragOffset = 0
                    }
                    if dx < -55 || predicted < -140 {
                        swipeDirection = 1
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.nextTrack()
                    } else if dx > 55 || predicted > 140 {
                        swipeDirection = -1
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.previousTrack()
                    }
                }
        )
    }
}

struct TrackRowView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    let track: Track
    var showsDownloadButton: Bool = true
    let onPlay: () -> Void

    @State private var showPlaylistPicker = false
    @State private var showArtistSheet = false
    @State private var showAlbumSheet = false

    private var accent: Color { player.accentColor }
    private var isCurrent: Bool { player.currentTrack?.id == track.id }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 10)
                    .frame(width: 52, height: 52)

                if isCurrent {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.black.opacity(0.48))
                        .frame(width: 52, height: 52)
                    Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(accent)
                }
            }
            .frame(width: 52, height: 52)
            .clipped()

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(track.title)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? accent : .white)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if track.isExplicit {
                        Text("E")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                    }
                }

                HStack(spacing: 4) {
                    if library.downloadingIDs.contains(track.id) {
                        TrackDownloadSubtitleView(
                            tracker: library.downloadProgressStore.tracker(for: track.id),
                            accent: accent
                        )
                    } else {
                        if showsDownloadButton && library.isDownloaded(track.id) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(accent)
                        }
                        if library.isFavorite(track.id) {
                            Image(systemName: "hand.thumbsup.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(accent)
                        }
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !track.formattedDuration.isEmpty {
                            Text("• \(track.formattedDuration)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let sizeStr = library.formattedFileSize(for: track.id) {
                            Text("• \(sizeStr)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }

            Spacer(minLength: 6)

            if showsDownloadButton {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if library.isDownloaded(track.id) {
                        library.removeDownload(track.id)
                    } else {
                        library.downloadTrack(track)
                    }
                } label: {
                    Group {
                        if library.downloadingIDs.contains(track.id) {
                            TrackDownloadRingView(
                                tracker: library.downloadProgressStore.tracker(for: track.id),
                                accent: accent
                            )
                        } else if library.isDownloaded(track.id) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(accent)
                        } else {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Menu {
                Button {
                    player.playNext(track)
                } label: {
                    Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }

                Button {
                    player.addToQueue(track)
                } label: {
                    Label("Add to Queue", systemImage: "text.append")
                }

                Divider()

                Button {
                    showArtistSheet = true
                } label: {
                    Label("Go to Artist", systemImage: "music.mic")
                }

                if !track.album.isEmpty || track.albumBrowseID != nil {
                    Button {
                        showAlbumSheet = true
                    } label: {
                        Label("Go to Album", systemImage: "square.stack")
                    }
                }

                Divider()

                Button {
                    library.toggleFavorite(track)
                } label: {
                    Label(
                        library.isFavorite(track.id) ? "Remove Like" : "Like",
                        systemImage: library.isFavorite(track.id) ? "hand.thumbsup.fill" : "hand.thumbsup"
                    )
                }

                Button {
                    library.toggleDislike(track)
                } label: {
                    Label(
                        library.isDisliked(track.id) ? "Undo Dislike" : "Dislike",
                        systemImage: library.isDisliked(track.id) ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                    )
                }

                Button {
                    if library.isSaved(track.id) {
                        library.removeTrackFromLibrary(track.id)
                    } else {
                        library.saveTrackToLibrary(track)
                    }
                } label: {
                    Label(
                        library.isSaved(track.id) ? "Remove from Library" : "Add to Library",
                        systemImage: library.isSaved(track.id) ? "minus.circle" : "plus"
                    )
                }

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
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: isCurrent)
        .animation(.easeInOut(duration: 0.18), value: player.isPlaying)
        .contentShape(Rectangle())
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { onPlay() }
        }
        .contextMenu {
            TrackContextMenuItems(
                track: track,
                onPlaylist: { showPlaylistPicker = true },
                onArtist: { showArtistSheet = true },
                onAlbum: { showAlbumSheet = true }
            )
        }
        .sheet(isPresented: $showPlaylistPicker) {
            AddToPlaylistSheet(track: track)
                .environmentObject(library)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showArtistSheet) {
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
        .sheet(isPresented: $showAlbumSheet) {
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
}

struct TrackContextMenuItems: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    let track: Track
    let onPlaylist: () -> Void
    let onArtist: () -> Void
    var onAlbum: (() -> Void)? = nil

    var body: some View {
        Button {
            player.playNext(track)
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            player.addToQueue(track)
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }

        Divider()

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

        Button {
            library.toggleFavorite(track)
        } label: {
            Label(
                library.isFavorite(track.id) ? "Remove Like" : "Like",
                systemImage: library.isFavorite(track.id) ? "hand.thumbsup.fill" : "hand.thumbsup"
            )
        }

        Button {
            library.toggleDislike(track)
        } label: {
            Label(
                library.isDisliked(track.id) ? "Undo Dislike" : "Dislike",
                systemImage: library.isDisliked(track.id) ? "hand.thumbsdown.fill" : "hand.thumbsdown"
            )
        }

        Button {
            onPlaylist()
        } label: {
            Label("Add to Playlist", systemImage: "music.note.list")
        }

        Divider()

        Button {
            onArtist()
        } label: {
            Label("Go to Artist", systemImage: "music.mic")
        }

        if let onAlbum, !track.album.isEmpty || track.albumBrowseID != nil {
            Button {
                onAlbum()
            } label: {
                Label("Go to Album", systemImage: "square.stack")
            }
        }

        if let shareURL = URL(string: "https://music.youtube.com/watch?v=\(track.id)") {
            ShareLink(item: shareURL, subject: Text(track.title), message: Text("\(track.title) — \(track.artist)")) {
                Label("Share Song", systemImage: "square.and.arrow.up")
            }
        }
    }
}

struct AddToPlaylistSheet: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) var dismiss
    let track: Track
    @State private var newName: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Create New Playlist") {
                    HStack {
                        TextField("Playlist name", text: $newName)
                        Button("Create") {
                            guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            library.createPlaylist(name: newName, initialTrack: track)
                            dismiss()
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                if !library.playlists.isEmpty {
                    Section("Existing Playlists") {
                        ForEach(library.playlists) { pl in
                            Button {
                                library.addTrack(track, to: pl.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "music.note.list")
                                        .foregroundStyle(.tint)
                                    Text(pl.name)
                                        .foregroundStyle(.white)
                                    Spacer()
                                    Text("\(pl.trackIDs.count)")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}


/// Isolated leaf view for per-track download subtitle — only this view re-renders on progress ticks.
private struct TrackDownloadSubtitleView: View {
    @ObservedObject var tracker: TrackDownloadProgress
    let accent: Color

    var body: some View {
        let prog = tracker.progress
        Text(prog.totalBytes > 0
             ? "Downloading \(prog.percentInt)% • \(prog.formattedMB)"
             : (prog.downloadedBytes > 0 ? "Downloading • \(prog.formattedMB)" : "Starting download..."))
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(accent)
            .lineLimit(1)
    }
}

/// Isolated leaf view for per-track circular download progress ring.
private struct TrackDownloadRingView: View {
    @ObservedObject var tracker: TrackDownloadProgress
    let accent: Color

    var body: some View {
        let prog = tracker.progress
        ZStack {
            Circle()
                .stroke(.white.opacity(0.18), lineWidth: 2)
                .frame(width: 26, height: 26)
            Circle()
                .trim(from: 0, to: max(0.06, prog.fraction))
                .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 26, height: 26)
                .animation(.easeOut(duration: 0.15), value: prog.fraction)
            Text("\(prog.percentInt)%")
                .font(.system(size: 7.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
        }
    }
}
