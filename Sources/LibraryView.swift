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
                            emptyText: "Tap the download button on any song to save it offline at 320 kbps."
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
                                     ? "\(library.downloadedIDs.count) offline songs (320 kbps)"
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

    private let accent = Color(red: 0.98, green: 0.18, blue: 0.28)

    var body: some View {
        Group {
            if tracks.isEmpty {
                ContentUnavailableView(title, systemImage: "music.note", description: Text(emptyText))
            } else {
                List {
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
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background((library.oledBlackMode ? Color.black : Color(red: 0.035, green: 0.035, blue: 0.045)).ignoresSafeArea())
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: 144)
                }
            }
        }
        .navigationTitle(title)
    }
}
