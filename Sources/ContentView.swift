import SwiftUI

struct ContentView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @State private var selectedTab: Int = 0
    @State private var showNowPlaying: Bool = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                HomeView()
                    .tabItem {
                        Label("Home", systemImage: "house.fill")
                    }
                    .tag(0)

                ExploreView()
                    .tabItem {
                        Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .tag(1)

                LibraryView()
                    .tabItem {
                        Label("Library", systemImage: "square.stack.fill")
                    }
                    .tag(2)

                SearchView()
                    .tabItem {
                        Label("Search", systemImage: "magnifyingglass")
                    }
                    .tag(3)
            }

            if let track = player.currentTrack {
                MiniPlayerBar(track: track) {
                    showNowPlaying = true
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 56)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingView()
                .environmentObject(player)
                .environmentObject(library)
                .presentationDragIndicator(.hidden)
        }
    }
}

struct MiniPlayerBar: View {
    @EnvironmentObject var player: AudioPlayerManager
    let track: Track
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 8)
                .frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.35), radius: 4, y: 2)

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
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
            }

            Button {
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

struct TrackRowView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    let track: Track
    let onPlay: () -> Void

    @State private var showPlaylistPicker = false

    private var isCurrent: Bool {
        player.currentTrack?.id == track.id
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 8)
                    .frame(width: 50, height: 50)

                if isCurrent {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.black.opacity(0.45))
                        .frame(width: 50, height: 50)
                    Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(track.title)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color(red: 0.98, green: 0.18, blue: 0.28) : .white)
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
                            .foregroundStyle(.secondary)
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
                    library.toggleFavorite(track)
                } label: {
                    Label(
                        library.isFavorite(track.id) ? "Remove Favorite" : "Favorite",
                        systemImage: library.isFavorite(track.id) ? "star.slash" : "star"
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
