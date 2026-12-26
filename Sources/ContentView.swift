import SwiftUI

struct ContentView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @State private var selectedTab: Int = 0
    @State private var showNowPlaying: Bool = false
    @Namespace private var tabPillNS

    var body: some View {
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
            .background(library.oledBlackMode ? Color.black.ignoresSafeArea() : Color(red: 0.04, green: 0.04, blue: 0.06).ignoresSafeArea())

            // Floating Liquid Glass Stack: Swipeable MiniPlayer + 3-Tab Pill Bar
            VStack(spacing: 10) {
                if let track = player.currentTrack {
                    SwipeableMiniPlayerBar(track: track) {
                        showNowPlaying = true
                    }
                    .padding(.horizontal, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                FloatingLiquidTabBar(selectedTab: $selectedTab, namespace: tabPillNS)
                    .padding(.horizontal, 24)
            }
            .padding(.bottom, 6)
        }
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingView()
                .environmentObject(player)
                .environmentObject(library)
                .presentationDragIndicator(.hidden)
        }
    }
}

struct FloatingLiquidTabBar: View {
    @Binding var selectedTab: Int
    var namespace: Namespace.ID

    private let items: [(tag: Int, title: String, icon: String)] = [
        (0, "Home", "house.fill"),
        (1, "Library", "square.stack.fill"),
        (2, "Search", "magnifyingglass")
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.tag) { item in
                let isSelected = selectedTab == item.tag
                Button {
                    if selectedTab != item.tag {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                            selectedTab = item.tag
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon)
                            .font(.system(size: 16, weight: .semibold))
                        if isSelected {
                            Text(item.title)
                                .font(.caption.weight(.bold))
                        }
                    }
                    .foregroundStyle(isSelected ? .black : .white.opacity(0.76))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(Color.white)
                                .matchedGeometryEffect(id: "ACTIVE_TAB_PILL", in: namespace)
                                .shadow(color: .white.opacity(0.25), radius: 8, y: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.26), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
        .shadow(color: .black.opacity(0.50), radius: 18, y: 8)
    }
}

struct SwipeableMiniPlayerBar: View {
    @EnvironmentObject var player: AudioPlayerManager
    let track: Track
    let onTap: () -> Void

    @State private var dragOffset: CGFloat = 0

    private var progressRatio: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, player.currentTime / player.duration)))
    }

    var body: some View {
        let accent = player.dominantColors.first ?? Color(red: 0.98, green: 0.18, blue: 0.28)

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 10)
                    .frame(width: 44, height: 44)
                    .shadow(color: accent.opacity(0.45), radius: 6, y: 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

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
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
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
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [accent.opacity(0.45), .white.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
        )
        .shadow(color: .black.opacity(0.48), radius: 16, y: 6)
        .offset(x: dragOffset)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .gesture(
            DragGesture(minimumDistance: 16)
                .onChanged { val in
                    if abs(val.translation.width) > abs(val.translation.height) {
                        dragOffset = val.translation.width * 0.45
                    }
                }
                .onEnded { val in
                    let dx = val.translation.width
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) {
                        dragOffset = 0
                    }
                    if dx < -55 {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.nextTrack()
                    } else if dx > 55 {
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
    let onPlay: () -> Void

    @State private var showPlaylistPicker = false
    @State private var showArtistSheet = false
    @State private var showAlbumSheet = false

    private let accent = Color(red: 0.98, green: 0.18, blue: 0.28)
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

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(track.title)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? accent : .white)
                        .lineLimit(1)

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
                    if library.isDownloaded(track.id) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(accent)
                    }
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !track.formattedDuration.isEmpty {
                        Text("• \(track.formattedDuration)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 8)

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
                        library.isFavorite(track.id) ? "Remove Favorite" : "Favorite",
                        systemImage: library.isFavorite(track.id) ? "heart.slash" : "heart"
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
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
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
                                        .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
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
