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

    private let accent = Color(red: 0.98, green: 0.18, blue: 0.28)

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
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.title3)
                                .foregroundStyle(player.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Downloads")
                                    .font(.headline)
                                Text(library.downloadingIDs.isEmpty
                                     ? (library.downloadedIDs.isEmpty
                                        ? "0 songs • \(library.formattedAvailableStorage) free"
                                        : "\(library.downloadedIDs.count) songs • \(library.formattedTotalDownloadsSize) used")
                                     : "Downloading \(library.downloadingIDs.count) song(s)...")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !library.downloadingIDs.isEmpty {
                                ProgressView()
                                    .tint(player.accentColor)
                                    .scaleEffect(0.8)
                            } else if !library.downloadedIDs.isEmpty {
                                Text("\(library.downloadedIDs.count)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(player.accentColor)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    NavigationLink {
                        TrackCollectionDetailView(
                            title: "Favorites",
                            tracks: library.favoriteTracks,
                            emptyText: "Heart any track to save it to Favorites (and sync with YT Music)."
                        )
                    } label: {
                        HStack {
                            Label("Favorites", systemImage: "heart.fill")
                            Spacer()
                            if !library.favoriteIDs.isEmpty {
                                Text("\(library.favoriteIDs.count)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink {
                        TrackCollectionDetailView(
                            title: "Songs",
                            tracks: library.savedTracks,
                            emptyText: "Songs you save or favorite will appear here."
                        )
                    } label: {
                        Label("Songs", systemImage: "music.note")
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
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text(item.subtitle.isEmpty ? "YT Music Playlist" : item.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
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
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text(item.subtitle.isEmpty ? "YT Music Album" : item.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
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
                            HStack {
                                Image(systemName: "music.note.list")
                                    .foregroundStyle(player.accentColor)
                                VStack(alignment: .leading) {
                                    Text(pl.name)
                                    Text("\(pl.trackIDs.count) songs")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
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
            .background((library.oledBlackMode ? Color.black : Color(red: 0.035, green: 0.035, blue: 0.045)).ignoresSafeArea())
            .overlay(ProgressiveTopBlurOverlay())
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: 144)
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
                                        .font(.subheadline.bold())
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 11)
                                        .background(Color.white, in: Capsule())
                                        .foregroundStyle(.black)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    let shuffled = tracks.shuffled()
                                    if let first = shuffled.first {
                                        player.isShuffleEnabled = true
                                        player.play(track: first, in: shuffled)
                                    }
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .font(.subheadline.bold())
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 11)
                                        .background(Color(white: 0.16), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    library.downloadAll(tracks)
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                } label: {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(player.accentColor)
                                        .frame(width: 44, height: 44)
                                        .background(Color(white: 0.16), in: Circle())
                                }
                                .buttonStyle(.plain)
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
                            TrackRowView(track: track) {
                                player.play(track: track, in: tracks)
                            }
                        }
                    }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background((library.oledBlackMode ? Color.black : Color(red: 0.035, green: 0.035, blue: 0.045)).ignoresSafeArea())
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: 144)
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
        let freeBytes = library.deviceAvailableStorageBytes
        let totalBytes = max(1, library.deviceTotalStorageBytes)
        let usedFraction = min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
        let otherUsedFraction = min(1.0, max(0.0, Double(max(0, totalBytes - freeBytes - usedBytes)) / Double(totalBytes)))
        let estMore = library.estimatedAdditionalSongsCount
        let avgStr = LibraryStore.formatBytes(library.averageSongBytes)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Offline Storage", systemImage: "internaldrive.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                if !library.downloadedIDs.isEmpty {
                    Button("Clear All") {
                        showClearAllConfirm = true
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("USED")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    Text(library.formattedTotalDownloadsSize)
                        .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(accent)
                    Text("\(library.downloadedIDs.count) songs")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text("AVAILABLE")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    Text(library.formattedAvailableStorage)
                        .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                    Text("iPhone free")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text("CAN FIT")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    Text("~\(estMore.formatted())")
                        .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.green)
                    Text("more songs")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let otherW = w * CGFloat(otherUsedFraction)
                let sonoraW = max(usedBytes > 0 ? 4 : 0, w * CGFloat(usedFraction))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.12))
                    HStack(spacing: 1) {
                        if otherW > 0 {
                            Rectangle()
                                .fill(.white.opacity(0.32))
                                .frame(width: otherW)
                        }
                        if sonoraW > 0 {
                            Rectangle()
                                .fill(accent)
                                .frame(width: sonoraW)
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 7)

            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Circle().fill(accent).frame(width: 7, height: 7)
                    Text("Sonora")
                }
                HStack(spacing: 4) {
                    Circle().fill(.white.opacity(0.35)).frame(width: 7, height: 7)
                    Text("Other Apps")
                }
                Spacer()
                Text("Avg ~\(avgStr)/song")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.white.opacity(0.10), lineWidth: 0.7)
        )
    }
}
