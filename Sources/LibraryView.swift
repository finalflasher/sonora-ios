import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        TrackCollectionDetailView(
                            title: "Songs",
                            tracks: library.savedTracks,
                            emptyText: "Songs you save or favorite will appear here."
                        )
                    } label: {
                        Label("Songs", systemImage: "music.note")
                    }

                    NavigationLink {
                        TrackCollectionDetailView(
                            title: "Favorites",
                            tracks: library.favoriteTracks,
                            emptyText: "Star any track to keep it in Favorites."
                        )
                    } label: {
                        Label("Favorites", systemImage: "star.fill")
                    }

                    NavigationLink {
                        TrackCollectionDetailView(
                            title: "Downloaded",
                            tracks: library.downloadedTracks,
                            emptyText: "Use the ••• menu on any song to download it for offline playback."
                        )
                    } label: {
                        HStack {
                            Label("Downloaded", systemImage: "arrow.down.circle.fill")
                            Spacer()
                            if !library.downloadedIDs.isEmpty {
                                Text("\(library.downloadedIDs.count)")
                                    .foregroundStyle(.secondary)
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
                                    .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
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
                        Text("Playlists")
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
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: 76)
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
        }
    }
}

struct TrackCollectionDetailView: View {
    @EnvironmentObject var player: AudioPlayerManager
    let title: String
    let tracks: [Track]
    let emptyText: String

    var body: some View {
        Group {
            if tracks.isEmpty {
                ContentUnavailableView(title, systemImage: "music.note", description: Text(emptyText))
            } else {
                List {
                    Section {
                        HStack(spacing: 12) {
                            Button {
                                if let first = tracks.first {
                                    player.isShuffleEnabled = false
                                    player.play(track: first, in: tracks)
                                }
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 12))
                                    .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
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
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 12))
                                    .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
                            }
                            .buttonStyle(.plain)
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
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: 76)
                }
            }
        }
        .navigationTitle(title)
    }
}
