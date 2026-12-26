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
                                .buttonStyle(.plain)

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
        let secondary = player.secondaryAccentColor

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 30, height: 30)
                    .background(accent.opacity(0.18), in: Circle())
                    .overlay(Circle().stroke(accent.opacity(0.34), lineWidth: 0.6))

                VStack(alignment: .leading, spacing: 1) {
                    Text("Offline Storage")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Avg ~\(avgStr)/song")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                }

                Spacer()

                if !library.downloadedIDs.isEmpty {
                    Button {
                        showClearAllConfirm = true
                    } label: {
                        Text("Clear All")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().fill(Color.red.opacity(0.22)))
                            .overlay(Capsule().stroke(Color.red.opacity(0.40), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Apple Liquid Glass Frosted Pill Metric Chips
            HStack(spacing: 8) {
                storageGlassPill(
                    title: "USED",
                    value: library.formattedTotalDownloadsSize,
                    subtitle: "\(library.downloadedIDs.count) songs",
                    tint: accent
                )

                storageGlassPill(
                    title: "FREE",
                    value: library.formattedAvailableStorage,
                    subtitle: "iPhone",
                    tint: .white
                )

                storageGlassPill(
                    title: "CAN FIT",
                    value: "~\(estMore.formatted())",
                    subtitle: "songs",
                    tint: secondary
                )
            }

            // Frosted Glass Capsule Storage Bar with 2-Contrast Monotone Gradient
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let otherW = w * CGFloat(otherUsedFraction)
                let sonoraW = max(usedBytes > 0 ? 6 : 0, w * CGFloat(usedFraction))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.10))
                        .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.5))
                    HStack(spacing: 1.5) {
                        if otherW > 0 {
                            Rectangle()
                                .fill(.white.opacity(0.32))
                                .frame(width: otherW)
                        }
                        if sonoraW > 0 {
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [accent, secondary],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: sonoraW)
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 8)

            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(LinearGradient(colors: [accent, secondary], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 7, height: 7)
                    Text("Sonora Offline")
                }
                HStack(spacing: 5) {
                    Circle().fill(.white.opacity(0.35)).frame(width: 7, height: 7)
                    Text("Other Apps")
                }
                Spacer()
            }
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.62))
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    accent.opacity(0.14),
                                    secondary.opacity(0.07),
                                    Color.clear
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
        )
        .shadow(color: .black.opacity(0.36), radius: 16, y: 8)
    }

    private func storageGlassPill(title: String, value: String, subtitle: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(tint.opacity(0.10)))
        }
        .overlay(
            Capsule()
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.26), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.7
                )
        )
    }
}
