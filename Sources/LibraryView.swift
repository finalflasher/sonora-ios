import SwiftUI
import UIKit

struct LibraryView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @ObservedObject var auth = YouTubeAuthManager.shared

    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var ytPlaylists: [YTCollectionItem] = []
    @State private var ytAlbums: [YTCollectionItem] = []

    private var accent: Color { player.accentColor }

    private var idleDownloadsRowSubtitle: String {
        library.downloadedIDs.isEmpty
            ? "0 songs • \(library.formattedAvailableStorage) free"
            : "\(library.downloadedIDs.count) songs • \(library.formattedTotalDownloadsSize) used"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        TrackCollectionDetailView(
                            title: "Downloads",
                            tracks: library.downloadedTracks,
                            emptyText: "Tap the download button on any song to save it offline at 320 kbps.",
                            isDownloadsView: true
                        )
                    } label: {
                        HStack(spacing: 12) {
                            libraryIconTile("arrow.down.circle.fill", color: player.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Downloads")
                                    .font(.body.weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if library.downloadingIDs.isEmpty {
                                    Text(idleDownloadsRowSubtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                } else {
                                    LibraryDownloadsSubtitleView(
                                        progressStore: library.downloadProgressStore,
                                        activeCount: library.downloadingIDs.count
                                    )
                                }
                            }
                            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            Spacer(minLength: 8)
                            if !library.downloadingIDs.isEmpty {
                                ProgressView()
                                    .tint(player.accentColor)
                                    .scaleEffect(0.8)
                            } else if !library.downloadedIDs.isEmpty {
                                Text("\(library.downloadedIDs.count)")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(player.accentColor)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    NavigationLink {
                        TrackCollectionDetailView(
                            title: "Favorites",
                            tracks: library.favoriteTracks,
                            emptyText: "Heart any track to save it to Favorites (and sync with YT Music)."
                        )
                    } label: {
                        HStack(spacing: 12) {
                            libraryIconTile("heart.fill", color: .pink)
                            Text("Favorites")
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            Spacer(minLength: 8)
                            if !library.favoriteIDs.isEmpty {
                                Text("\(library.favoriteIDs.count)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    NavigationLink {
                        TrackCollectionDetailView(
                            title: "Songs",
                            tracks: library.savedTracks,
                            emptyText: "Songs you save or favorite will appear here."
                        )
                    } label: {
                        HStack(spacing: 12) {
                            libraryIconTile("music.note", color: .indigo)
                            Text("Songs")
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            Spacer(minLength: 8)
                            if !library.savedTracks.isEmpty {
                                Text("\(library.savedTracks.count)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                if auth.isSignedIn && (!ytPlaylists.isEmpty || !ytAlbums.isEmpty) {
                    Section("YouTube Music Synced") {
                        ForEach(ytPlaylists) { item in
                            NavigationLink {
                                YTCollectionDetailView(item: item)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImageView(url: item.highResArtworkURL, cornerRadius: 8)
                                        .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.body.weight(.medium))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Text(item.subtitle.isEmpty ? "YT Music Playlist" : item.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                }
                            }
                        }

                        ForEach(ytAlbums) { item in
                            NavigationLink {
                                YTCollectionDetailView(item: item)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImageView(url: item.highResArtworkURL, cornerRadius: 8)
                                        .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.body.weight(.medium))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Text(item.subtitle.isEmpty ? "YT Music Album" : item.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    ForEach(library.playlists) { pl in
                        NavigationLink {
                            TrackCollectionDetailView(
                                title: pl.name,
                                tracks: library.tracks(for: pl),
                                emptyText: "Add songs to \"\(pl.name)\" from Search or Home."
                            )
                        } label: {
                            HStack(spacing: 12) {
                                libraryIconTile("music.note.list", color: player.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pl.name)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text("\(pl.trackIDs.count) songs")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            library.deletePlaylist(library.playlists[idx].id)
                        }
                    }
                } header: {
                    HStack {
                        Text("Local Playlists")
                        Spacer()
                        Button {
                            showNewPlaylistAlert = true
                        } label: {
                            Label("New", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }

                if !library.recentlyPlayed.isEmpty {
                    Section("Recently Played") {
                        ForEach(library.recentlyPlayed.prefix(10)) { track in
                            TrackRowView(track: track) {
                                player.play(track: track, in: library.recentlyPlayed)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(SonoraSurface.canvasBackground(oledBlack: library.oledBlackMode).ignoresSafeArea())
            .overlay(ProgressiveTopBlurOverlay())
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: SonoraMetrics.bottomBarInset)
            }
            .navigationTitle("Library")
            .alert("New Playlist", isPresented: $showNewPlaylistAlert) {
                TextField("Playlist Name", text: $newPlaylistName)
                Button("Create") {
                    library.createPlaylist(name: newPlaylistName)
                    newPlaylistName = ""
                }
                Button("Cancel", role: .cancel) {
                    newPlaylistName = ""
                }
            }
            .onAppear {
                library.refreshStorageStatsIfNeeded()
            }
            .task {
                if auth.isSignedIn && ytPlaylists.isEmpty && ytAlbums.isEmpty {
                    async let pls = YouTubeMusicService.shared.fetchUserPlaylists()
                    async let albs = YouTubeMusicService.shared.fetchUserAlbums()
                    (ytPlaylists, ytAlbums) = await (pls, albs)
                }
            }
            .onChange(of: auth.isSignedIn) { _, signedIn in
                if signedIn {
                    Task {
                        async let pls = YouTubeMusicService.shared.fetchUserPlaylists()
                        async let albs = YouTubeMusicService.shared.fetchUserAlbums()
                        (ytPlaylists, ytAlbums) = await (pls, albs)
                    }
                } else {
                    ytPlaylists = []
                    ytAlbums = []
                }
            }
        }
    }

    private func libraryIconTile(_ systemName: String, color: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct TrackCollectionDetailView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    let title: String
    let tracks: [Track]
    let emptyText: String
    var isDownloadsView: Bool = false

    @State private var showClearAllConfirm = false
    private var accent: Color { player.accentColor }

    var body: some View {
        Group {
            if tracks.isEmpty && !isDownloadsView {
                ContentUnavailableView(title, systemImage: "music.note", description: Text(emptyText))
            } else {
                List {
                    if isDownloadsView {
                        Section {
                            downloadsStorageCard
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        }
                    }

                    if tracks.isEmpty {
                        Section {
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.down.circle")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                                Text("No Downloaded Songs Yet")
                                    .font(.headline)
                                Text(emptyText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .listRowBackground(Color.clear)
                        }
                    } else {
                    Section {
                        VStack(spacing: 10) {
                            HStack(spacing: 10) {
                                Button {
                                    if let first = tracks.first {
                                        player.isShuffleEnabled = false
                                        player.play(track: first, in: tracks)
                                    }
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: SonoraMetrics.minTapTarget)
                                        .background(Color.white, in: Capsule())
                                        .foregroundStyle(.black)
                                }
                                .buttonStyle(SonoraPressButtonStyle())

                                Button {
                                    let shuffled = tracks.shuffled()
                                    if let first = shuffled.first {
                                        player.isShuffleEnabled = true
                                        player.play(track: first, in: shuffled)
                                    }
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: SonoraMetrics.minTapTarget)
                                        .background(.ultraThinMaterial, in: Capsule())
                                        .overlay(
                                            Capsule()
                                                .fill(player.accentColor.opacity(0.14))
                                        )
                                        .overlay(
                                            Capsule()
                                                .stroke(.white.opacity(0.20), lineWidth: 0.7)
                                        )
                                        .foregroundStyle(.white)
                                }
                                .buttonStyle(SonoraPressButtonStyle())

                                if !isDownloadsView {
                                Button {
                                    library.downloadAll(tracks)
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                } label: {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(player.accentColor)
                                        .frame(width: 44, height: 44)
                                        .background(.ultraThinMaterial, in: Circle())
                                        .overlay(
                                            Circle()
                                                .stroke(.white.opacity(0.20), lineWidth: 0.7)
                                        )
                                }
                                .buttonStyle(.plain)
                                }
                            }

                            if library.bulkDownloadTotal > 0 {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .tint(player.accentColor)
                                        .scaleEffect(0.8)
                                    Text("Downloading \(library.bulkDownloadCompleted)/\(library.bulkDownloadTotal) offline...")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    }

                    Section {
                        ForEach(tracks) { track in
                            TrackRowView(track: track, showsDownloadButton: !isDownloadsView) {
                                player.play(track: track, in: tracks)
                            }
                        }
                    }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(SonoraSurface.canvasBackground(oledBlack: library.oledBlackMode).ignoresSafeArea())
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: SonoraMetrics.bottomBarInset)
                }
            }
        }
        .navigationTitle(title)
        .alert("Clear All Downloads?", isPresented: $showClearAllConfirm) {
            Button("Delete All (\(library.formattedTotalDownloadsSize))", role: .destructive) {
                library.clearAllDownloads()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove all offline audio files from your iPhone.")
        }
    }

    private var downloadsStorageCard: some View {
        let usedBytes = library.totalDownloadsBytes
        let totalBytes = max(1, library.deviceTotalStorageBytes)
        let usedFraction = min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Offline Storage")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("\(library.formattedTotalDownloadsSize) used • \(library.downloadedIDs.count) songs")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !library.downloadedIDs.isEmpty {
                    Button("Clear All", role: .destructive) {
                        showClearAllConfirm = true
                    }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.plain)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.10))
                    Capsule()
                        .fill(accent)
                        .frame(width: max(usedBytes > 0 ? 6 : 0, geo.size.width * CGFloat(usedFraction)))
                }
            }
            .frame(height: 5)
            .animation(.easeInOut(duration: 0.35), value: usedFraction)

            Text("\(library.formattedAvailableStorage) free on iPhone")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(.white.opacity(0.10), lineWidth: 0.7)
        )
    }

}


/// Isolated leaf view for the Library Downloads row subtitle while downloads are active.
private struct LibraryDownloadsSubtitleView: View {
    @ObservedObject var progressStore: DownloadProgressStore
    let activeCount: Int

    var body: some View {
        let text: String = {
            if let prog = progressStore.summaryProgress, prog.totalBytes > 0 {
                return "Downloading \(prog.percentInt)% • \(prog.formattedMB)"
            }
            return "Downloading \(activeCount) song(s)..."
        }()
        Text(text)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}
