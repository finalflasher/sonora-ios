import SwiftUI

struct ArtistDetailView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    let artistName: String
    let browseID: String?

    @State private var pageData: ArtistPageData?
    @State private var isLoading: Bool = true
    private var accent: Color { player.accentColor }

    var body: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    // Hero Header (strictly width-clamped so wide artist banners NEVER overflow screen!)
                    ZStack(alignment: .bottomLeading) {
                        ArtworkImageView(url: pageData?.artworkURL, cornerRadius: 0)
                            .frame(width: geo.size.width, height: 260)
                            .clipped()
                            .overlay(
                                LinearGradient(
                                    colors: [.clear, .black.opacity(0.55), library.oledBlackMode ? .black : Color(red: 0.05, green: 0.05, blue: 0.07)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                    VStack(alignment: .leading, spacing: 6) {
                        Text("ARTIST")
                            .font(.caption2.weight(.heavy))
                            .tracking(2)
                            .foregroundStyle(accent)

                        Text(artistName)
                            .font(.largeTitle.bold())
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        if let sub = pageData?.subtitle {
                            Text(sub)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                }

                if isLoading {
                    ProgressView("Loading artist...")
                        .tint(accent)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else if let data = pageData {
                    // Action Pills
                    HStack(spacing: 12) {
                        Button {
                            if let first = data.topTracks.first {
                                player.isShuffleEnabled = false
                                player.play(track: first, in: data.topTracks)
                            }
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.white, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            let shuf = data.topTracks.shuffled()
                            if let first = shuf.first {
                                player.isShuffleEnabled = true
                                player.play(track: first, in: shuf)
                            }
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 18)

                    // Albums Shelf
                    if !data.albums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Albums & EPs")
                                .font(.title3.bold())
                                .padding(.horizontal, 18)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(data.albums) { album in
                                        NavigationLink {
                                            YTCollectionDetailView(item: album)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ArtworkImageView(url: album.highResArtworkURL, cornerRadius: 14)
                                                    .frame(width: 148, height: 148)
                                                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                                                Text(album.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                    .frame(width: 148, alignment: .leading)
                                                Text(album.subtitle.isEmpty ? "Album" : album.subtitle)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .frame(width: 148, alignment: .leading)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 18)
                            }
                        }
                    }

                    // Top Songs
                    if !data.topTracks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Top Songs")
                                .font(.title3.bold())
                                .padding(.horizontal, 18)

                            LazyVStack(spacing: 10) {
                                ForEach(data.topTracks) { track in
                                    TrackRowView(track: track) {
                                        player.play(track: track, in: data.topTracks)
                                    }
                                    .padding(.horizontal, 18)
                                }
                            }
                        }
                    }
                }

                Spacer(minLength: 130)
            }
            .frame(width: geo.size.width, alignment: .leading)
        }
        }
        .background(library.oledBlackMode ? Color.black.ignoresSafeArea() : Color(red: 0.05, green: 0.05, blue: 0.07).ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isLoading = true
            pageData = await YouTubeMusicService.shared.fetchArtistPage(
                name: artistName,
                browseID: browseID,
                filterAI: library.filterAICovers
            )
            isLoading = false
        }
    }
}

struct YTCollectionDetailView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    let item: YTCollectionItem

    @State private var tracks: [Track] = []
    @State private var isLoading: Bool = true
    private let accent = Color(red: 0.98, green: 0.18, blue: 0.28)

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                ArtworkImageView(url: item.highResArtworkURL ?? tracks.first?.highResArtworkURL, cornerRadius: 18)
                    .frame(width: 210, height: 210)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                    .padding(.top, 14)

                VStack(spacing: 4) {
                    Text(item.title)
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !tracks.isEmpty {
                        Text("\(tracks.count) tracks")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)

                if isLoading {
                    ProgressView("Loading tracks...")
                        .tint(accent)
                        .padding(.top, 30)
                } else if tracks.isEmpty {
                    ContentUnavailableView("No Tracks Found", systemImage: "music.note")
                } else {
                    HStack(spacing: 10) {
                        Button {
                            if let first = tracks.first {
                                player.isShuffleEnabled = false
                                player.play(track: first, in: tracks)
                            }
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color.white, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            let shuf = tracks.shuffled()
                            if let first = shuf.first {
                                player.isShuffleEnabled = true
                                player.play(track: first, in: shuf)
                            }
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            library.downloadAll(tracks)
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.title2)
                                .foregroundStyle(accent)
                                .frame(width: 44, height: 44)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 18)

                    if library.bulkDownloadTotal > 0 {
                        HStack(spacing: 8) {
                            ProgressView()
                                .tint(accent)
                                .scaleEffect(0.8)
                            Text("Downloading \(library.bulkDownloadCompleted)/\(library.bulkDownloadTotal) offline...")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                    }

                    LazyVStack(spacing: 10) {
                        ForEach(tracks) { track in
                            TrackRowView(track: track) {
                                player.play(track: track, in: tracks)
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }

                Spacer(minLength: 130)
            }
        }
        .background(library.oledBlackMode ? Color.black.ignoresSafeArea() : Color(red: 0.05, green: 0.05, blue: 0.07).ignoresSafeArea())
        .navigationTitle(item.isAlbum ? "Album" : "Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isLoading = true
            tracks = await YouTubeMusicService.shared.fetchCollectionTracks(browseID: item.id)
            if tracks.isEmpty {
                tracks = await YouTubeMusicService.shared.search(query: item.title, filter: .songs, filterAI: library.filterAICovers)
            }
            isLoading = false
        }
    }
}
